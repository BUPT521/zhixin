#!/bin/sh
# 把旧的 .dump.enc（openssl enc -aes-256-cbc -pbkdf2）迁移成带认证的 .dump.gcm，
# 见运维手册 §4.3 的旧备份迁移。
#
# 用法：
#   migrate-legacy-backup.sh [--delete-old] [文件...]
# 不给文件时处理 /opt/zhixin/backup 下全部 *.dump.enc。每份依次：openssl 解密、
# pg_restore -l 核对归档、用 backup_crypt.py 重新加密、解密回读并与原明文 cmp。
# 全部通过之后默认保留旧文件，加 --delete-old 才删除；目标 .dump.gcm 已存在时跳过，
# 重复执行不会覆盖已经迁移好的文件。任一步失败以非零退出并删掉本次生成的 .gcm。
set -eu
umask 077

dir=${ZHIXIN_BACKUP_DIR:-/opt/zhixin/backup}
key=${ZHIXIN_BACKUP_KEY:-/etc/zhixin/backup.key}
ops=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
crypt="$ops/backup_crypt.py"

usage() {
  echo "usage: $0 [--delete-old] [file ...]" >&2
}

delete_old=0
while [ $# -gt 0 ]; do
  case "$1" in
    --delete-old) delete_old=1 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) usage; exit 2 ;;
    *) break ;;
  esac
  shift
done

[ -r "$key" ] || { echo "migrate-legacy-backup: backup key $key is not readable" >&2; exit 1; }
[ -f "$crypt" ] || { echo "migrate-legacy-backup: $crypt not found" >&2; exit 1; }
command -v openssl >/dev/null 2>&1 || { echo "migrate-legacy-backup: openssl not found" >&2; exit 1; }

work=$(mktemp -d)
list="$work/files"
partial=
cleanup() {
  rc=$?
  trap - EXIT HUP INT TERM
  [ -n "$partial" ] && rm -f "$partial"
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT HUP INT TERM

if [ $# -gt 0 ]; then
  printf '%s\n' "$@" > "$list"
else
  [ -d "$dir" ] || { echo "migrate-legacy-backup: backup directory $dir does not exist" >&2; exit 1; }
  find "$dir" -maxdepth 1 -type f -name '*.dump.enc' | sort > "$list"
fi

count=0
migrated=0
while IFS= read -r old; do
  [ -n "$old" ] || continue
  count=$((count + 1))
  case "$old" in
    *.dump.enc) ;;
    *) echo "skip $old: not a *.dump.enc file" >&2; continue ;;
  esac
  new=${old%.enc}.gcm
  if [ -e "$new" ]; then
    echo "skip $old: $new already exists"
    continue
  fi

  plain="$work/legacy.dump"
  readback="$work/readback.dump"
  rm -f "$plain" "$readback"
  echo "migrating $old -> $new"

  # 旧格式没有认证标签，只能用 openssl 解密；解密之后立刻用 pg_restore -l 确认归档完整。
  if ! openssl enc -d -aes-256-cbc -pbkdf2 -in "$old" -out "$plain" -pass "file:$key"; then
    echo "migrate-legacy-backup: openssl decrypt failed for $old" >&2
    exit 1
  fi
  if ! pg_restore -l "$plain" > "$work/contents.list"; then
    echo "migrate-legacy-backup: pg_restore -l rejected $old" >&2
    exit 1
  fi
  grep -q 'TABLE DATA' "$work/contents.list" \
    || { echo "migrate-legacy-backup: $old lists no table data" >&2; exit 1; }

  # 重新加密并回读核对：目标先记进 partial，失败时由 trap 删除，避免留下没核对过的文件。
  partial=$new
  if ! python3 -I "$crypt" encrypt "$key" "$plain" "$new"; then
    echo "migrate-legacy-backup: re-encrypt failed for $old" >&2
    exit 1
  fi
  if ! python3 -I "$crypt" decrypt "$key" "$new" "$readback"; then
    echo "migrate-legacy-backup: authenticated decrypt failed for $new" >&2
    exit 1
  fi
  if ! cmp -s "$plain" "$readback"; then
    echo "migrate-legacy-backup: read-back differs from decrypted $old" >&2
    exit 1
  fi
  partial=
  rm -f "$plain" "$readback"
  migrated=$((migrated + 1))

  if [ "$delete_old" = "1" ]; then
    rm -f "$old"
    echo "migrated $old -> $new (old file deleted)"
  else
    echo "migrated $old -> $new (old file kept; rerun with --delete-old to remove it)"
  fi
done < "$list"

if [ "$count" = "0" ]; then
  echo "no *.dump.enc found"
else
  echo "done: $count legacy file(s) seen, $migrated migrated, $((count - migrated)) skipped"
fi
