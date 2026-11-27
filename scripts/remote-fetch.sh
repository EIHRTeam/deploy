#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=scripts/common.sh
source "$script_dir/common.sh"

: "${DEPLOY_ACTION_RCLONE_CONFIG:?}"
: "${DEPLOY_ACTION_DEPLOY_BASE:?}"
: "${DEPLOY_ACTION_UUID:?}"
: "${DEPLOY_ACTION_S3_BUCKET:?}"
: "${DEPLOY_ACTION_OBJECT_KEY:?}"
: "${DEPLOY_ACTION_ARTIFACT_SHA256:?}"
: "${DEPLOY_ACTION_KEEP_ARCHIVE:?}"

base="$DEPLOY_ACTION_DEPLOY_BASE"
uuid="$DEPLOY_ACTION_UUID"
bucket="$DEPLOY_ACTION_S3_BUCKET"
object_key="$DEPLOY_ACTION_OBJECT_KEY"
artifact_sha256="$DEPLOY_ACTION_ARTIFACT_SHA256"
keep_archive="$DEPLOY_ACTION_KEEP_ARCHIVE"

[[ "$artifact_sha256" =~ ^[0-9a-f]{64}$ ]] ||
  fail "The artifact SHA256 is missing or invalid."
[ -r "$DEPLOY_ACTION_RCLONE_CONFIG" ] ||
  fail "The temporary rclone config is missing."

require_command base64
config_b64="$(base64 -w0 <"$DEPLOY_ACTION_RCLONE_CONFIG")"
[ -n "$config_b64" ] || fail "The temporary rclone config is empty."

set +e
{
  printf 'BASE=%q\n' "$base"
  printf 'UUID=%q\n' "$uuid"
  printf 'BUCKET=%q\n' "$bucket"
  printf 'KEY=%q\n' "$object_key"
  printf 'SHA=%q\n' "$artifact_sha256"
  printf 'KEEP=%q\n' "$keep_archive"
  printf 'CONFIG_B64=%q\n' "$config_b64"
  cat <<'REMOTE'
set -euo pipefail

archive="$BASE/$UUID.tar.zst"
dest="$BASE/$UUID"

mkdir -p -- "$BASE"
cfg="$(mktemp "${TMPDIR:-/tmp}/deploy-rclone.XXXXXX")"
trap 'rm -f -- "$cfg"' EXIT
chmod 600 "$cfg"
printf '%s' "$CONFIG_B64" | base64 -d >"$cfg"

RCLONE_CONFIG="$cfg" rclone copyto "deployoss:$BUCKET/$KEY" "$archive" \
  --stats=15s --stats-one-line
rm -f -- "$cfg"

printf '%s  %s\n' "$SHA" "$archive" | sha256sum -c -

mkdir -p -- "$dest"
zstd -dc "$archive" | tar -xf - -C "$dest"

if [ "$KEEP" != "true" ]; then
  rm -f -- "$archive"
else
  printf 'Kept remote archive: %s\n' "$archive"
fi
printf 'Extracted deploy artifacts to %s\n' "$dest"
REMOTE
} | ssh_exec bash -s
rc=$?
set -e

if [ "$rc" -ne 0 ]; then
  printf '::error::Remote download/extract failed on %s@%s (exit %s).\n' \
    "$DEPLOY_ACTION_SSH_USER" "$DEPLOY_ACTION_SSH_HOST" "$rc" >&2
  exit "$rc"
fi
