#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=scripts/common.sh
source "$script_dir/common.sh"

: "${DEPLOY_ACTION_UUID:?}"
: "${DEPLOY_ACTION_REMOTE_ROOT:?}"
: "${DEPLOY_ACTION_SSH_HOST:?}"
: "${DEPLOY_ACTION_SSH_PORT:?}"
: "${DEPLOY_ACTION_SSH_USER:?}"

remote_script="$(
  printf 'ROOT=%q\n' "$DEPLOY_ACTION_REMOTE_ROOT"
  cat <<'REMOTE'
set -euo pipefail

missing=""
for cmd in bash tar zstd rclone sha256sum base64 mktemp; do
  command -v "$cmd" >/dev/null 2>&1 || missing="$missing $cmd"
done
if [ -n "$missing" ]; then
  printf 'Missing required command(s) on the target host:%s\n' "$missing" >&2
  exit 20
fi

{
  printf 'remote rclone: %s\n' "$(rclone version 2>/dev/null | sed -n '1p' || true)"
  printf 'remote zstd: %s\n' "$(zstd --version 2>/dev/null | sed -n '1p' || true)"
} >&2

case "$ROOT" in
  "~") base="$HOME" ;;
  "~/"*) base="$HOME/${ROOT:2}" ;;
  /*) base="$ROOT" ;;
  *) base="$HOME/$ROOT" ;;
esac
[ -n "$base" ] || {
  printf 'Unable to resolve the remote deploy root.\n' >&2
  exit 21
}
mkdir -p -- "$base"
if [ ! -w "$base" ] || [ ! -x "$base" ]; then
  printf 'Remote deploy root is not writable: %s\n' "$base" >&2
  exit 22
fi
printf '__DEPLOY_BASE__=%s\n' "$base"
REMOTE
)"

out="$(printf '%s\n' "$remote_script" | ssh_exec bash -s)" || {
  fail "SSH preflight failed for ${DEPLOY_ACTION_SSH_USER}@${DEPLOY_ACTION_SSH_HOST}:${DEPLOY_ACTION_SSH_PORT}."
}

deploy_base="$(printf '%s\n' "$out" | sed -n 's/^__DEPLOY_BASE__=//p' | tail -n 1)"
[ -n "$deploy_base" ] ||
  fail "The target host did not report a deploy base directory."

deploy_base="${deploy_base%/}"
[ -n "$deploy_base" ] || deploy_base="/"
deploy_dir="${deploy_base%/}/$DEPLOY_ACTION_UUID"

set_env DEPLOY_ACTION_DEPLOY_BASE "$deploy_base"
set_env DEPLOY_ACTION_DEPLOY_DIR "$deploy_dir"
set_output "deploy-dir" "$deploy_dir"

info "Remote deploy root: $deploy_base"
info "Remote deploy directory: $deploy_dir"
