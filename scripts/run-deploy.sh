#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=scripts/common.sh
source "$script_dir/common.sh"

: "${DEPLOY_ACTION_DEPLOY_DIR:?}"
: "${DEPLOY_ACTION_DEPLOY_BASE:?}"
: "${DEPLOY_ACTION_UUID:?}"
: "${DEPLOY_ACTION_MODE:?}"

deploy_dir="$DEPLOY_ACTION_DEPLOY_DIR"
deploy_base="$DEPLOY_ACTION_DEPLOY_BASE"
uuid="$DEPLOY_ACTION_UUID"
mode="$DEPLOY_ACTION_MODE"

case "$mode" in
  script)
    script_file="${DEPLOY_ACTION_DEPLOY_SCRIPT_FILE:-}"
    [ -n "$script_file" ] || fail "The deploy script path is missing."
    if [ ! -f "$script_file" ] || [ ! -r "$script_file" ]; then
      fail "deploy-script is not a readable file: $script_file"
    fi
    ;;
  command)
    deploy_command="${DEPLOY_ACTION_DEPLOY_COMMAND:-}"
    [ -n "$deploy_command" ] || fail "deploy-command is empty."
    ;;
  *)
    fail "Unknown deploy mode: $mode"
    ;;
esac

set +e
{
  printf 'cd -- %q || exit 1\n' "$deploy_dir"
  printf 'export DEPLOY_DIR=%q\n' "$deploy_dir"
  printf 'export DEPLOY_UUID=%q\n' "$uuid"
  printf 'export DEPLOY_ROOT=%q\n' "$deploy_base"
  if [ "$mode" = "script" ]; then
    cat -- "$script_file"
  else
    printf '%s\n' "$deploy_command"
  fi
} | ssh_exec "exec bash -s"
rc=$?
set -e

if [ "$rc" -ne 0 ]; then
  printf '::error::Deploy script failed on %s@%s (exit %s).\n' \
    "$DEPLOY_ACTION_SSH_USER" "$DEPLOY_ACTION_SSH_HOST" "$rc" >&2
  exit "$rc"
fi
