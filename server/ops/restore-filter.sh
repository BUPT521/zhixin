#!/bin/sh
# 只对隔离恢复库执行。源库必须是同一实例停写后的权威状态，不能使用同一份旧备份。
set -eu
umask 077
fail() { echo "restore-filter: $*" >&2; exit 1; }
[ "$#" = 2 ] || fail "usage: restore-filter.sh source_database zhixin_restore_check"
source_db=$1
target=$2
case "$source_db:$target" in *[!A-Za-z0-9_:]*) fail "invalid database name" ;; esac
case "$target" in zhixin_restore_check|zhixin_verify_[0-9]*) ;; *) fail "target must be an isolated recovery database" ;; esac
[ -n "$source_db" ] && [ "$source_db" != "$target" ] || fail "source and target must differ"
pg_runas=${ZHIXIN_PG_RUNAS-postgres}
pg() {
  if [ -n "$pg_runas" ]; then
    runuser -u "$pg_runas" -- psql -X -q -v ON_ERROR_STOP=1 "$@"
  else
    psql -X -q -v ON_ERROR_STOP=1 "$@"
  fi
}

work=$(mktemp -d)
trap 'rm -f "$work/state" "$work/apply"; rmdir "$work"' EXIT
trap 'exit 1' INT TERM HUP
# 单条查询取得一致快照。COPY 的文本转义保护行分隔符，正文和密码摘要只导出二次摘要。
pg -d "$source_db" > "$work/state" <<'SQL'
COPY (
  SELECT 'install' AS kind, install_id AS owner, '' AS item, '' AS sub, '' AS revision FROM public.server_install
  UNION ALL SELECT 'user', id, '', '', encode(sha256(convert_to(password_hash,'UTF8')),'hex') FROM public.app_user
  UNION ALL SELECT 'sync', user_id, '', '', generation::text FROM public.sync_account
  UNION ALL SELECT 'row', user_id, table_name, row_id, encode(sha256(convert_to(payload::text,'UTF8')),'hex')
    FROM public.sync_row WHERE deleted_at IS NULL
  UNION ALL SELECT 'backup', user_id, id, '', sha256 FROM public.backup
  UNION ALL SELECT 'attachment', user_id, sha256, '', '' FROM public.attachment
  UNION ALL SELECT 'feedback', id, '', '', '' FROM public.feedback
) TO STDOUT;
SQL

cat > "$work/apply" <<'SQL'
BEGIN;
SET LOCAL search_path = pg_catalog, public;
CREATE TEMP TABLE current_state (kind text, owner text, item text, sub text, revision text,
 PRIMARY KEY(kind,owner,item,sub)) ON COMMIT DROP;
COPY current_state FROM STDIN;
SQL
cat "$work/state" >> "$work/apply"
cat >> "$work/apply" <<'SQL'
\.
DO $check$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM public.server_install i JOIN current_state c ON c.kind='install' AND c.owner=i.install_id)
    OR (SELECT count(*) FROM current_state WHERE kind='install') <> 1
 THEN RAISE EXCEPTION 'installation mismatch'; END IF;
END $check$;
ANALYZE current_state;
DELETE FROM public.app_user u WHERE NOT EXISTS
 (SELECT FROM current_state c WHERE c.kind='user' AND c.owner=u.id);
-- 旧会话、密钥与验证码均不得随恢复生效。密码已变更时要求走邮箱找回密码。
DELETE FROM public.session;
DELETE FROM public.api_key;
DELETE FROM public.auth_code;
UPDATE public.app_user u SET password_hash='!reset-required' WHERE NOT EXISTS
 (SELECT FROM current_state c WHERE c.kind='user' AND c.owner=u.id
   AND c.revision=encode(sha256(convert_to(u.password_hash,'UTF8')),'hex'));
DELETE FROM public.sync_rebaseline_session;
DELETE FROM public.sync_device;
DELETE FROM public.sync_row r WHERE NOT EXISTS
 (SELECT FROM current_state c JOIN public.sync_account a ON a.user_id=c.owner
   WHERE c.kind='sync' AND c.owner=r.user_id AND c.revision=a.generation::text)
 OR (r.deleted_at IS NULL AND NOT EXISTS
 (SELECT FROM current_state c WHERE c.kind='row' AND c.owner=r.user_id AND c.item=r.table_name
 AND c.sub=r.row_id AND c.revision=encode(sha256(convert_to(r.payload::text,'UTF8')),'hex')));
-- 恢复后的世代必须高于源库与恢复库，避免沿用停写前的游标。
-- 如果用户在备份之后才首次同步，恢复库还没有该用户的同步状态。
INSERT INTO public.sync_account AS a (user_id, generation)
SELECT u.id, coalesce(c.revision::integer, 1) + 1
FROM public.app_user u LEFT JOIN current_state c ON c.kind='sync' AND c.owner=u.id
WHERE c.owner IS NOT NULL OR EXISTS (SELECT FROM public.sync_account WHERE user_id=u.id)
ON CONFLICT (user_id) DO UPDATE
SET generation=greatest(a.generation+1, excluded.generation), updated_at=now();
DELETE FROM public.backup b WHERE NOT EXISTS
 (SELECT FROM current_state c WHERE c.kind='backup' AND c.owner=b.user_id AND c.item=b.id AND c.revision=b.sha256);
DELETE FROM public.attachment a WHERE NOT EXISTS
 (SELECT FROM current_state c WHERE c.kind='attachment' AND c.owner=a.user_id AND c.item=a.sha256);
DELETE FROM public.feedback f WHERE NOT EXISTS
 (SELECT FROM current_state c WHERE c.kind='feedback' AND c.owner=f.id);
COMMIT;
SQL
pg -d "$target" < "$work/apply"
echo "restore-filter: reconciled deletions in $target"
