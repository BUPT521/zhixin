#!/bin/sh
# CI 与本地演练：在真实 PostgreSQL 上走一遍备份→加密→回读→解密→恢复，以及上传失败、
# 重入与旧备份迁移三条支路。本脚本需要能连上的 PostgreSQL（pg_dump、pg_restore、psql、
# createdb）、openssl 与 python3-cryptography；没有 PostgreSQL 的机器只跑 Python 单测。
#
# 连接串默认取 ZHIXIN_TEST_DATABASE_URL，没有设置时用
# postgresql://zhixin_test@localhost:5432/zhixin_test?sslmode=disable。演练新建两个
# 临时库（源库与 verify-backup.sh 恢复出来的库）并在结束时删除，不碰已有库里的数据。
set -eu
umask 077

url=${ZHIXIN_TEST_DATABASE_URL:-postgresql://zhixin_test@localhost:5432/zhixin_test?sslmode=disable}
rest=${url#*://}
userinfo=${rest%%/*}
hostport=${userinfo##*@}
pg_user=${userinfo%@*}
pg_host=${hostport%%:*}
pg_port=${hostport##*:}
case "$pg_port" in ''|*[!0-9]*) pg_port=5432 ;; esac
export PGHOST="$pg_host" PGPORT="$pg_port" PGUSER="$pg_user" PGSSLMODE=disable

ops=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
srcdb=

die() {
  echo "ci-backup-restore: $*" >&2
  exit 1
}

cleanup() {
  rc=$?
  trap - EXIT HUP INT TERM
  if [ -n "$srcdb" ]; then
    psql -q -d postgres -c "DROP DATABASE IF EXISTS $srcdb" >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT HUP INT TERM

command -v pg_dump >/dev/null 2>&1 || die "pg_dump not found"
command -v pg_restore >/dev/null 2>&1 || die "pg_restore not found"
command -v psql >/dev/null 2>&1 || die "psql not found"
command -v openssl >/dev/null 2>&1 || die "openssl not found"
psql -At -d postgres -c 'select 1' >/dev/null 2>&1 \
  || die "cannot connect to PostgreSQL at $pg_host:$pg_port as $pg_user"

# 1. 临时源库：不建真实业务表，只放核对会用到的那几张与一批数据行。
srcdb="zhixin_drill_src_$$"
createdb "$srcdb" || die "createdb $srcdb failed"
psql -q -v ON_ERROR_STOP=1 -d "$srcdb" <<'SQL'
create table server_install (id integer primary key, schema_version integer not null);
insert into server_install values (1, 37);
create table schema_migrations (version text primary key, applied_at timestamptz not null default now());
insert into schema_migrations (version) values ('0001'), ('0002');
create table llm_provider (id integer primary key, name text not null);
insert into llm_provider values (1, 'drill-a'), (2, 'drill-b');
create table llm_model (id integer primary key, name text not null);
insert into llm_model values (1, 'zhixin-chat');
create table llm_route (id integer primary key, provider_id integer not null, model_id integer not null);
insert into llm_route values (1, 1, 1), (2, 2, 1), (3, 1, 1);
create table drill_row (id integer primary key, payload text not null);
insert into drill_row select g, repeat('x', 100) from generate_series(1, 500) g;
SQL
rows=$(psql -At -d "$srcdb" -c 'select count(*) from drill_row')
[ "$rows" = "500" ] || die "source database has $rows drill rows, expected 500"

# 2. 演练用的密钥、api.env 与 ossutil 替身：上传对象落到 $work/offsite，失败路径由
#    ZHIXIN_DRILL_UPLOAD_FAIL=1 触发，不访问任何真实对象存储。
keyfile="$work/backup.key"
python3 -c 'import base64, os; print(base64.b64encode(os.urandom(32)).decode())' > "$keyfile"
cat > "$work/api.env" <<'EOF'
ZHIXIN_S3_ACCESS_KEY=drill-access-key
ZHIXIN_S3_SECRET_KEY=drill-secret-key
ZHIXIN_S3_ENDPOINT=oss-drill.invalid
ZHIXIN_S3_REGION=cn-drill
ZHIXIN_S3_BUCKET=zhixin-drill
EOF
mkdir -p "$work/bin" "$work/backup" "$work/offsite"
cat > "$work/bin/ossutil" <<EOF
#!/bin/sh
# 演练用替身：只接受 cp <源文件> oss://<bucket>/<键>，把对象复制到 $work/offsite。
set -eu
root='$work/offsite'
if [ "\${ZHIXIN_DRILL_UPLOAD_FAIL:-0}" = "1" ]; then
  echo "ossutil: simulated upload failure" >&2
  exit 1
fi
[ "\${1:-}" = "cp" ] || { echo "ossutil: unexpected command \${1:-}" >&2; exit 2; }
mkdir -p "\$root/db-backups"
cp "\$2" "\$root/db-backups/\$(basename "\$3")"
EOF
chmod 700 "$work/bin/ossutil"

run_backup() {
  # 参数 1 为 1 时让 ossutil 替身失败，用来核对上传失败的退出码与 stderr。
  env \
    ZHIXIN_DRILL_UPLOAD_FAIL="${1:-0}" \
    ZHIXIN_BACKUP_DIR="$work/backup" \
    ZHIXIN_BACKUP_KEY="$keyfile" \
    ZHIXIN_API_ENV="$work/api.env" \
    ZHIXIN_OSSUTIL="$work/bin/ossutil" \
    ZHIXIN_DB_NAME="$srcdb" \
    ZHIXIN_GLITCHTIP_DB_NAME="$srcdb" \
    ZHIXIN_PG_RUNAS= \
    ZHIXIN_BACKUP_LOCK="$work/backup.lock" \
    "$ops/backup-db.sh"
}

# 超期的每日、每周、每月文件先放进去，第一次备份之后应当被保留策略删掉。
touch -d '20 days ago' "$work/backup/zhixin-20200101000000.dump"
touch -d '100 days ago' "$work/backup/weekly-20200101000000.dump"
touch -d '400 days ago' "$work/backup/monthly-20200101000000.dump"

# 3. 备份：pg_dump、加密、认证回读与 pg_restore -l 核对、上传都应当通过。
run_backup > "$work/backup.log" 2> "$work/backup.err" \
  || { cat "$work/backup.err" >&2; die "backup-db.sh failed"; }
grep -q '^uploaded db-backups/zhixin-.*\.dump\.gcm ' "$work/backup.log" \
  || die "backup did not report a verified upload"
for old in zhixin-20200101000000.dump weekly-20200101000000.dump monthly-20200101000000.dump; do
  [ ! -e "$work/backup/$old" ] || die "expired backup $old was not pruned"
done
for label in zhixin glitchtip; do
  daily=$(find "$work/backup" -maxdepth 1 -type f -name "$label-*.dump" | head -n 1)
  [ -n "$daily" ] || die "no $label daily dump was written"
  offsite=$(find "$work/offsite/db-backups" -maxdepth 1 -type f -name "$label-*.dump.gcm" | head -n 1)
  [ -n "$offsite" ] || die "no encrypted $label object was uploaded"
done
[ -z "$(find "$work/backup" -maxdepth 1 -type f -name '.*.gcm')" ] \
  || die "encrypted temp file left in backup directory"

# 4. 恢复验证：对离站加密对象跑 --latest（认证解密 + pg_restore -l）与 --full
#    （建临时库恢复，核对表数量与配置表行数）。
run_verify() {
  env \
    ZHIXIN_BACKUP_DIR="$work/offsite/db-backups" \
    ZHIXIN_BACKUP_KEY="$keyfile" \
    ZHIXIN_DB_NAME="$srcdb" \
    ZHIXIN_PG_RUNAS= \
    "$ops/verify-backup.sh" "$1"
}
run_verify --latest
run_verify --full

# 5. 上传失败：必须写 stderr 并以非零退出，本地完整备份仍然保留。
if run_backup 1 > "$work/fail.log" 2> "$work/fail.err"; then
  die "backup-db.sh succeeded although upload failed"
fi
grep -q 'upload of db-backups/' "$work/fail.err" || die "upload failure was not reported on stderr"
find "$work/backup" -maxdepth 1 -type f -name 'zhixin-*.dump' | grep -q . \
  || die "local dump was lost after upload failure"

# 6. 重入：锁被占用时第二轮必须快速失败，不排队也不写第二份导出。
flock "$work/backup.lock" -c 'sleep 3' &
holder=$!
sleep 1
if run_backup > "$work/lock.log" 2> "$work/lock.err"; then
  die "backup-db.sh succeeded while another run held the lock"
fi
grep -q 'another backup run holds' "$work/lock.err" || die "lock contention was not reported"
wait "$holder"

# 7. 旧备份迁移：把一份旧格式 .dump.enc 解出并重加密，默认保留旧文件；
#    再迁移第二份并加 --delete-old，旧文件才被删除。
legacy="$work/legacy"
mkdir -p "$legacy"
first=$(find "$work/backup" -maxdepth 1 -type f -name 'zhixin-*.dump' | head -n 1)
openssl enc -aes-256-cbc -pbkdf2 -salt -in "$first" \
  -out "$legacy/zhixin-legacy1.dump.enc" -pass "file:$keyfile"
run_migrate() {
  env \
    ZHIXIN_BACKUP_DIR="$legacy" \
    ZHIXIN_BACKUP_KEY="$keyfile" \
    "$ops/migrate-legacy-backup.sh" "$@"
}
run_migrate
[ -f "$legacy/zhixin-legacy1.dump.gcm" ] || die "legacy backup was not re-encrypted"
[ -f "$legacy/zhixin-legacy1.dump.enc" ] || die "old file was deleted without --delete-old"
python3 -I "$ops/backup_crypt.py" decrypt "$keyfile" \
  "$legacy/zhixin-legacy1.dump.gcm" "$work/readback.dump"
cmp -s "$first" "$work/readback.dump" || die "migrated backup differs from the original dump"

openssl enc -aes-256-cbc -pbkdf2 -salt -in "$first" \
  -out "$legacy/zhixin-legacy2.dump.enc" -pass "file:$keyfile"
run_migrate --delete-old
[ -f "$legacy/zhixin-legacy2.dump.gcm" ] || die "legacy backup with --delete-old was not re-encrypted"
[ ! -e "$legacy/zhixin-legacy2.dump.enc" ] || die "--delete-old did not remove the old file"

echo "backup/encrypt/decrypt/restore drill passed on $pg_host:$pg_port ($srcdb)"
