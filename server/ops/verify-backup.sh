#!/bin/sh
# 核对 /opt/zhixin/backup 下最近一份备份是否可用，供部署工作流与恢复演练使用，见运维手册 §4.3。
#
#   verify-backup.sh --latest   取最新的 daily .gcm 或 .dump，认证解密并读出归档目录
#   verify-backup.sh --full     在 --latest 的基础上建临时库恢复，核对表数量与配置表行数
#
# 认证解密与 pg_restore -l 任一步失败都以非零退出；--full 还会把恢复出来的库与生产库
# 逐表核对，核对完删除临时库。默认以 postgres 账号调用 psql 与 pg_restore，把
# ZHIXIN_PG_RUNAS 设为空字符串时按当前账号执行，配合 PGHOST、PGPORT、PGUSER 使用。
set -eu
umask 077

usage() {
  echo "usage: $0 [--latest|--full]" >&2
}

mode=latest
for arg in "$@"; do
  case "$arg" in
    --latest) mode=latest ;;
    --full) mode=full ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 2 ;;
  esac
done

dir=${ZHIXIN_BACKUP_DIR:-/opt/zhixin/backup}
key=${ZHIXIN_BACKUP_KEY:-/etc/zhixin/backup.key}
db=${ZHIXIN_DB_NAME:-zhixin}
pg_runas=${ZHIXIN_PG_RUNAS-postgres}
ops=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
crypt="$ops/backup_crypt.py"

work=$(mktemp -d)
tempdb=

die() {
  echo "verify-backup: $*" >&2
  exit 1
}

pg() {
  if [ -n "$pg_runas" ]; then
    runuser -u "$pg_runas" -- "$@"
  else
    "$@"
  fi
}

cleanup() {
  rc=$?
  trap - EXIT HUP INT TERM
  if [ -n "$tempdb" ]; then
    pg psql -q -d postgres -c "DROP DATABASE IF EXISTS $tempdb" >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT HUP INT TERM

# 取最新的一份 daily 备份：weekly- 与 monthly- 是副本，恢复入口只看每日这一份。
[ -d "$dir" ] || die "backup directory $dir does not exist"
latest=$(find "$dir" -maxdepth 1 -type f \
  \( -name 'zhixin-*.dump.gcm' -o -name 'zhixin-*.dump' \) \
  -printf '%T@ %p\n' 2>/dev/null | sort -k1,1nr | head -n 1 | cut -d' ' -f2-)
[ -n "$latest" ] || die "no zhixin-*.dump or zhixin-*.dump.gcm under $dir"

encrypted=0
case "$latest" in
  *.gcm)
    [ -r "$key" ] || die "backup key $key is not readable"
    [ -f "$crypt" ] || die "$crypt not found"
    dump="$work/zhixin.dump"
    encrypted=1
    python3 -I "$crypt" decrypt "$key" "$latest" "$dump" \
      || die "authenticated decrypt failed for $latest"
    ;;
  *)
    dump=$latest
    ;;
esac

pg_restore -l "$dump" > "$work/contents.list" || die "pg_restore -l rejected $latest"
entries=$(grep -c 'TABLE DATA' "$work/contents.list" || true)
[ "$entries" -gt 0 ] || die "$latest lists no table data"

if [ "$mode" = "latest" ]; then
  if [ "$encrypted" = "1" ]; then
    echo "verified $latest (authenticated, $entries table data entries)"
  else
    echo "verified $latest (unencrypted dump, $entries table data entries)"
  fi
  exit 0
fi

# --full：恢复到临时库，核对表数量与配置表行数，核对完由 trap 删除临时库。
source_tables=$(pg psql -At -v ON_ERROR_STOP=1 -d "$db" -c \
  "select count(*) from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE'")
[ "$source_tables" -gt 0 ] || die "database $db has no tables to compare"

tempdb="zhixin_verify_$(date +%Y%m%d%H%M%S)_$$"
pg createdb "$tempdb" || die "createdb $tempdb failed"
pg pg_restore --no-owner --no-privileges --exit-on-error -d "$tempdb" < "$dump" \
  || die "pg_restore into $tempdb failed"

sh "$ops/restore-filter.sh" "$db" "$tempdb" || die "deletion reconciliation failed"
restored_tables=$(pg psql -At -v ON_ERROR_STOP=1 -d "$tempdb" -c \
  "select count(*) from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE'")
[ "$restored_tables" = "$source_tables" ] \
  || die "table count mismatch: $db has $source_tables, restored database has $restored_tables"

# 这几张表只在后台改配置或执行迁移时变化，日常写入不会让核对忽真忽假；
# 恢复出来的库有一张对不上就说明备份不完整，直接失败。
for table in server_install schema_migrations llm_provider llm_model llm_route; do
  exists=$(pg psql -At -v ON_ERROR_STOP=1 -d "$db" -c "select to_regclass('public.$table') is not null")
  if [ "$exists" != "t" ]; then
    echo "verify-backup: skip $table (absent in $db)"
    continue
  fi
  want=$(pg psql -At -v ON_ERROR_STOP=1 -d "$db" -c "select count(*) from $table")
  got=$(pg psql -At -v ON_ERROR_STOP=1 -d "$tempdb" -c "select count(*) from $table")
  [ "$want" = "$got" ] || die "row count mismatch on $table: $db has $want, restored has $got"
  echo "verified $table rows=$got"
done

installs=$(pg psql -At -v ON_ERROR_STOP=1 -d "$tempdb" -c "select count(*) from server_install")
[ "$installs" = "1" ] || die "server_install has $installs rows, expected 1"

if [ "$encrypted" = "1" ]; then
  echo "verified $latest (authenticated, restored $restored_tables tables into $tempdb)"
else
  echo "verified $latest (unencrypted dump, restored $restored_tables tables into $tempdb)"
fi
