#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=scripts/common.sh
source "$script_dir/common.sh"

: "${DEPLOY_ACTION_ARTIFACTS_ABS:?}"
: "${DEPLOY_ACTION_COMPRESSION_LEVEL:?}"
: "${DEPLOY_ACTION_RCLONE_CONFIG:?}"
: "${DEPLOY_ACTION_STATE_DIR:?}"
: "${DEPLOY_ACTION_UUID:?}"
: "${DEPLOY_ACTION_S3_BUCKET:?}"
: "${DEPLOY_ACTION_OBJECT_KEY:?}"

artifacts_dir="$DEPLOY_ACTION_ARTIFACTS_ABS"
level="$DEPLOY_ACTION_COMPRESSION_LEVEL"

[ -d "$artifacts_dir" ] || fail "Artifacts directory does not exist: $artifacts_dir"
first_entry="$(find "$artifacts_dir" -mindepth 1 -maxdepth 1 -print -quit)"
[ -n "$first_entry" ] ||
  fail "Artifacts directory is empty: $artifacts_dir. Put build output there before running this action."

require_command tar
require_command zstd
require_command sha256sum
require_command rclone

umask 077
archive="$DEPLOY_ACTION_STATE_DIR/${DEPLOY_ACTION_UUID}.tar.zst"
partial="$archive.partial"
trap 'rm -f -- "$partial"' EXIT

info "Packaging $artifacts_dir with zstd level $level"
tar -C "$artifacts_dir" -cf - . | zstd -"$level" -T0 -q -f -o "$partial" ||
  fail "Failed to package the artifacts directory."
[ -s "$partial" ] || fail "The generated archive is empty."
mv -- "$partial" "$archive"

artifact_sha256="$(sha256sum "$archive" | awk '{ print $1 }')"
[[ "$artifact_sha256" =~ ^[0-9a-f]{64}$ ]] ||
  fail "Failed to compute the archive SHA256."
set_env DEPLOY_ACTION_ARTIFACT_SHA256 "$artifact_sha256"
set_output "artifact-sha256" "$artifact_sha256"

info "Uploading deployoss:${DEPLOY_ACTION_S3_BUCKET}/${DEPLOY_ACTION_OBJECT_KEY}"
rclone --config "$DEPLOY_ACTION_RCLONE_CONFIG" copyto \
  "$archive" "deployoss:${DEPLOY_ACTION_S3_BUCKET}/${DEPLOY_ACTION_OBJECT_KEY}" \
  --stats=15s --stats-one-line

rm -f -- "$archive"
info "Upload complete (sha256 $artifact_sha256)."
