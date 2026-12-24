#!/bin/sh
# ExecStartPre for the Beijing production service. Never source or print api.env.
set -eu
fail() {
  echo "production OSS: verify $1" >&2
  exit 1
}
[ "${ZHIXIN_S3_REGION:-}" = cn-beijing ] || fail ZHIXIN_S3_REGION
[ "${ZHIXIN_S3_ENDPOINT:-}" = oss-cn-beijing-internal.aliyuncs.com ] || fail ZHIXIN_S3_ENDPOINT
[ "${ZHIXIN_S3_USE_SSL:-}" = 1 ] || fail ZHIXIN_S3_USE_SSL
[ "${ZHIXIN_S3_REFERER:-}" = https://zhixin.chensiyuan.work ] || fail ZHIXIN_S3_REFERER
[ -n "${ZHIXIN_S3_BUCKET:-}" ] || fail ZHIXIN_S3_BUCKET
