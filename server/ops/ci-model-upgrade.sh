#!/bin/sh
# 仅连接本机 CI 的 PostgreSQL 服务，所有业务数据都在本次创建的空库内合成。
set -eu
umask 077
cd "$(dirname "$0")/.."
die() { echo "ci-model-upgrade: $*" >&2; exit 1; }

url=${ZHIXIN_TEST_DATABASE_URL:?set ZHIXIN_TEST_DATABASE_URL}
case "$url" in
  postgresql://zhixin_test@localhost:*/zhixin_test[?]sslmode=disable|\
  postgresql://zhixin_test@127.0.0.1:*/zhixin_test[?]sslmode=disable) ;;
  *) die "expected the local zhixin_test PostgreSQL service" ;;
esac
server=${url%/*}
port=${server#*@*:}
case "$port" in ''|*[!0-9]*) die "invalid PostgreSQL port" ;; esac

work=$(mktemp -d)
db="zhixin_model_upgrade_$$"
created=no
cleanup() {
  rc=$?
  trap - EXIT HUP INT TERM
  if [ "$created" = yes ]; then
    dropdb --maintenance-db="$url" "$db" || rc=1
  fi
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# 仓库浅克隆时由工作流先取回这个提交。不能用现行 schema 删列来模拟旧库。
old=8d6981b2e9e0d665db761c685c7f3af8ada34a85
git show "$old:server/internal/store/pg/schema.sql" > "$work/old.sql"
api="$work/zhixin-api$(go env GOEXE)"
go build -o "$api" ./cmd/zhixin-api
createdb --maintenance-db="$url" --template=template0 "$db"
created=yes
export ZHIXIN_DATABASE_URL="$server/$db?sslmode=disable"
export ZHIXIN_CODE_SECRET=ci-model-upgrade-verification-code-only
export ZHIXIN_TELEMETRY_SECRET=ci-model-upgrade-telemetry-test-only
export PGCLIENTENCODING=UTF8 PGOPTIONS='-c client_min_messages=warning'
sql() { psql -X -q -v ON_ERROR_STOP=1 -d "$ZHIXIN_DATABASE_URL" "$@"; }
sql -f "$work/old.sql"
sql <<'SQL'
INSERT INTO app_user(id,password_hash) VALUES ('u','fixture');
INSERT INTO llm_provider(id,base_url) VALUES
  ('a','https://a.invalid'), ('b','https://b.invalid'), ('c','https://c.invalid');
INSERT INTO llm_model(name,kind) VALUES ('chat','chat'), ('vec','embedding');
INSERT INTO llm_route(model,provider_id,upstream_model,priority,weight,position,
                      cached_input_price,input_price,output_price) VALUES
  ('chat','a','alpha',0,3,0,10,20,50),
  ('chat','b','beta',0,7,1,10,20,50),
  ('chat','c','alpha',0,1,2,11,20,50),
  ('vec','a','vec-v1',1,1,0,NULL,9,NULL);
INSERT INTO llm_usage(user_id,day,api_key_id,cost_micro_yuan,input_tokens,cached_tokens,attempts,failures)
  VALUES ('u','2025-01-01','',2401,91,20,3,1), ('u','2025-01-01','key',1599,45,0,1,0);
INSERT INTO llm_instance_usage VALUES ('2025-01-01',2000,4900);
INSERT INTO nowpay_charge(id,user_id,day,points,cost_micro_yuan,status)
  VALUES ('charge','u','2025-01-01',1,2000,'succeeded');
SQL

# 每种拒绝都须保全原库结构和全部合成数据。忽略新版 pg_dump 随机生成的会话口令。
snapshot() {
  pg_dump -d "$ZHIXIN_DATABASE_URL" --schema=public --no-owner --no-privileges > "$work/dump"
  sed '/^\\restrict /d; /^\\unrestrict /d' "$work/dump" > "$1"
}
reject() {
  expected=$1
  shift
  snapshot "$work/before"
  if "$@" > "$work/rejected" 2>&1; then
    die "expected rejection: $expected"
  fi
  grep -Fq "$expected" "$work/rejected" || { cat "$work/rejected" >&2; die "unexpected rejection"; }
  snapshot "$work/after"
  cmp "$work/before" "$work/after" || die "rejected operation modified the database"
}

export ZHIXIN_APPLY_SCHEMA=1
reject 'schema verification failed' "$api" check-schema
reject 'model_upgrade.sql' sql -f ops/model_routing.sql
reject 'model_upgrade.sql' sql -f ops/model_accounting.sql
reject '同一模型的同一优先级存在多个采购价格' sql -f ops/model_upgrade.sql
approve="INSERT INTO pg_temp.checked_model_versions VALUES ('chat','verified-v1');"
split="INSERT INTO pg_temp.checked_route_priorities VALUES ('chat','c','alpha',0,11,20,50,2);"
upgrade() { sql -f ops/model_upgrade_inputs.sql "$@" -f ops/model_upgrade.sql; }
reject '多来源别名尚未核验' upgrade -c "$split"
reject '模型名或版本无效' upgrade -c "$split" -c "INSERT INTO pg_temp.checked_model_versions VALUES ('chat',' ');"
reject '采购报价与原库不符' upgrade -c "$approve" -c \
  "INSERT INTO pg_temp.checked_route_priorities VALUES ('chat','c','alpha',0,NULL,20,50,2);"

# 计量检查发生在路由变更之后，每次拒绝都必须一并撤回路由 DDL 和优先级修改。
blocked() {
  sql -c "$1"
  reject '请先完成未结算' upgrade -c "$approve" -c "$split"
  sql -c "$2"
}
blocked "UPDATE llm_usage SET reserved_micro_yuan=1" "UPDATE llm_usage SET reserved_micro_yuan=0"
blocked "INSERT INTO llm_settlement_failure(user_id,day,kind,reserved_micro_yuan) VALUES ('u',current_date,'chat',1)" \
  "DELETE FROM llm_settlement_failure"
blocked "INSERT INTO llm_charge_pending(user_id,day,chargeable_micro_yuan) VALUES ('u',current_date,1)" \
  "DELETE FROM llm_charge_pending"
for state in pending processing; do
  blocked "UPDATE nowpay_charge SET status='$state'" "UPDATE nowpay_charge SET status='succeeded'"
done

# 对照迁移前后的账本、采购合计与核销流水，避免用新价目重算旧账。
ledger() {
  sql -At <<'SQL'
SELECT * FROM llm_usage ORDER BY user_id, day, kind, api_key_id;
SELECT day, provider_micro_yuan FROM llm_instance_usage ORDER BY day;
SELECT * FROM nowpay_charge ORDER BY id;
SQL
}
ledger > "$work/ledger"
upgrade -c "$approve" -c "$split"
sql -f ops/point_grant.sql
"$api" check-schema
ledger > "$work/upgraded"
cmp "$work/ledger" "$work/upgraded" || die "legacy billing changed"
sql -At -F '|' > "$work/routes" <<'SQL'
SELECT r.model,m.model_version,r.provider_id,r.upstream_model,r.priority,r.weight,r.position,
       g.cached_input_price,g.input_price,g.output_price
FROM llm_route r JOIN llm_model m ON r.model=m.name
JOIN llm_route_group g USING(model,priority)
ORDER BY r.model,r.provider_id;
SELECT count(*) FROM llm_route_group;
SELECT version,input_points,cached_input_points,output_points,peak_multiplier,embedding_points,pdf_page_units FROM llm_tariff;
SQL
diff -u --strip-trailing-cr - "$work/routes" <<'EXPECTED'
chat|verified-v1|a|alpha|0|3|0|10|20|50
chat|verified-v1|b|beta|0|7|1|10|20|50
chat|verified-v1|c|alpha|2|1|2|11|20|50
vec|vec-v1|a|vec-v1|1|1|0||9|
3
v1|100|2|400|2|25|50000
EXPECTED
echo "model upgrade: atomic rollback, schema check and legacy billing verified"
