#!/bin/sh
# 每日 pg_dump 到 /opt/zhixin/backup，加密、回读核对之后再传一份到对象存储，见运维手册 §4.3。
#
# 口径：flock 防重入，上一轮没有结束时直接失败而不排队；加密之后立刻认证解密回读并
# 与原文件 cmp，再用 pg_restore -l 核对归档目录，两项都通过才上传；上传失败写 stderr
# 并以非零退出，systemd 记为 failed。临时文件由 EXIT trap 清理，
# 目录与文件权限依赖 umask 077。
#
# 默认取生产路径。恢复演练与 CI 可以用下面的环境变量覆盖，含义与默认值见赋值处：
#   ZHIXIN_BACKUP_DIR  ZHIXIN_BACKUP_KEY  ZHIXIN_BACKUP_ENV  ZHIXIN_OSSUTIL
#   ZHIXIN_DB_NAME     ZHIXIN_GLITCHTIP_DB_NAME  ZHIXIN_PG_RUNAS  ZHIXIN_BACKUP_LOCK
# ZHIXIN_PG_RUNAS 默认为 postgres，设成空字符串时按当前账号直接调用 pg_dump，
# 配合 PGHOST、PGPORT、PGUSER 使用（CI 的 PostgreSQL 服务容器就是这样跑的）。
set -eu
umask 077

dir=${ZHIXIN_BACKUP_DIR:-/opt/zhixin/backup}
key=${ZHIXIN_BACKUP_KEY:-/etc/zhixin/backup.key}
env_file=${ZHIXIN_BACKUP_ENV:-/etc/zhixin/backup.env}
oss=${ZHIXIN_OSSUTIL:-/usr/local/bin/ossutil}
db=${ZHIXIN_DB_NAME:-zhixin}
glitch_db=${ZHIXIN_GLITCHTIP_DB_NAME-glitchtip}
lock=${ZHIXIN_BACKUP_LOCK:-/run/zhixin-backup.lock}
pg_runas=${ZHIXIN_PG_RUNAS-postgres}
# backup_crypt.py 与脚本安装在同一目录，演练时整个目录一起复制即可。
ops=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
crypt="$ops/backup_crypt.py"

ts=$(date +%Y%m%d%H%M%S)
die() {
  echo "backup: $*" >&2
  exit 1
}

cleanup() {
  rc=$?
  trap - EXIT HUP INT TERM
  rm -f "$dir"/.zhixin-"$ts".* "$dir"/.glitchtip-"$ts".*
  exit "$rc"
}
trap cleanup EXIT HUP INT TERM

pg() {
  if [ -n "$pg_runas" ]; then
    runuser -u "$pg_runas" -- "$@"
  else
    "$@"
  fi
}

# 前置条件先查齐：离站备份缺口令、配置或上传工具时直接失败，不能只留一份本地副本。
[ -d "$dir" ] || die "backup directory $dir does not exist"
[ -f "$crypt" ] || die "$crypt not found"
[ -r "$key" ] || die "backup key $key is not readable"
[ -r "$env_file" ] || die "api env $env_file is not readable"
[ -x "$oss" ] || die "ossutil $oss is not executable"

ak=$(sed -n 's/^ZHIXIN_S3_ACCESS_KEY=//p' "$env_file")
sk=$(sed -n 's/^ZHIXIN_S3_SECRET_KEY=//p' "$env_file")
ep=$(sed -n 's/^ZHIXIN_S3_ENDPOINT=//p' "$env_file")
rg=$(sed -n 's/^ZHIXIN_S3_REGION=//p' "$env_file")
bk=$(sed -n 's/^ZHIXIN_S3_BUCKET=//p' "$env_file")
[ -n "$bk" ] || die "ZHIXIN_S3_BUCKET is empty in $env_file"
[ -n "$ep" ] || die "ZHIXIN_S3_ENDPOINT is empty in $env_file"
[ -n "$rg" ] || die "ZHIXIN_S3_REGION is empty in $env_file"
[ -n "$ak" ] || die "ZHIXIN_S3_ACCESS_KEY is empty in $env_file"
[ -n "$sk" ] || die "ZHIXIN_S3_SECRET_KEY is empty in $env_file"

backup_one() {
  label=$1
  source=$2
  if [ "$label" = "zhixin" ]; then
    archive_label=""
    archive_glob="[0-9]*"
  else
    archive_label="$label-"
    archive_glob="$label-*"
  fi
  part="$dir/.$label-$ts.dump.part"
  enc="$dir/.$label-$ts.dump.gcm"
  saved="$dir/$label-$ts.dump"
  verify="$dir/.$label-$ts.verify.dump"
  toc="$dir/.$label-$ts.toc"

  pg pg_dump -Fc "$source" > "$part" || { echo "backup: pg_dump $source failed" >&2; return 1; }
  mv "$part" "$saved"

  if [ "$(date +%u)" = "7" ]; then cp -p "$saved" "$dir/weekly-$archive_label$ts.dump"; fi
  if [ "$(date +%d)" = "01" ]; then cp -p "$saved" "$dir/monthly-$archive_label$ts.dump"; fi

  # 保留期限见运维手册 §4.3：每日 14 天、每周 90 天、每月 365 天。
  # zhixin 使用 [0-9]* 匹配，避免误删 weekly-glitchtip-* 与 monthly-glitchtip-*。
  find "$dir" -maxdepth 1 -name "$label-*.dump" -mtime +13 -delete
  find "$dir" -maxdepth 1 -name "weekly-$archive_glob.dump" -mtime +89 -delete
  find "$dir" -maxdepth 1 -name "monthly-$archive_glob.dump" -mtime +364 -delete

  # 加密之后先认证解密回读，再核对归档目录，通过之后才上传。
  python3 -I "$crypt" encrypt "$key" "$saved" "$enc" || { echo "backup: encrypt $saved failed" >&2; return 1; }
  python3 -I "$crypt" decrypt "$key" "$enc" "$verify" || { echo "backup: authenticated decrypt of $enc failed" >&2; return 1; }
  cmp -s "$saved" "$verify" || { echo "backup: decrypted copy differs from $saved" >&2; return 1; }
  pg_restore -l "$verify" > "$toc" || { echo "backup: pg_restore -l rejected $saved" >&2; return 1; }
  grep -q 'TABLE DATA' "$toc" || { echo "backup: archive lists no table data" >&2; return 1; }
  entries=$(grep -c 'TABLE DATA' "$toc" || true)

  if ! OSS_ACCESS_KEY_ID="$ak" OSS_ACCESS_KEY_SECRET="$sk" "$oss" cp "$enc" "oss://$bk/db-backups/$label-$ts.dump.gcm" \
    -e "$ep" --region "$rg" >/dev/null 2>&1; then
    echo "backup: upload of db-backups/$label-$ts.dump.gcm failed; local copy $saved kept" >&2
    return 1
  fi

  echo "uploaded db-backups/$label-$ts.dump.gcm (verified $entries table data entries, local $saved)"
}

# 同一时刻只允许一轮：上一轮还在上传时重入会把同一时刻的导出写重。
exec 9>"$lock" || die "cannot open lock file $lock"
flock -n 9 || die "another backup run holds $lock"

status=0
if backup_one zhixin "$db"; then
  if [ "${ZHIXIN_OBJECT_BACKUP:-0}" = 1 ]; then
    if ! python3 -I "$ops/object_backup.py" snapshot "$ts"; then
      status=1
    elif [ "$(date +%u)" = 7 ]; then
      python3 -I "$ops/object_backup.py" verify "$ts" || status=1
    fi
  fi
else
  status=1
fi
# 错误上报库与业务库分开加密上传；设为空字符串时跳过，供不运行 GlitchTip 的演练使用。
if [ -n "$glitch_db" ]; then
  backup_one glitchtip "$glitch_db" || status=1
fi
if [ "$status" != 0 ]; then
  logger -p daemon.err -t zhixin-backup "backup or restore verification failed" || true
fi
exit "$status"
