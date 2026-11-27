#!/usr/bin/env bash
# Shared helpers for the deploy action scripts.
# shellcheck shell=bash

set -euo pipefail

info() {
  printf '%s\n' "$*"
}

notice() {
  printf '::notice::%s\n' "$*"
}

warning() {
  printf '::warning::%s\n' "$*"
}

fail() {
  printf '::error::%s\n' "$*" >&2
  exit 1
}

require_value() {
  local name="$1"
  local value="${2:-}"
  [ -n "$value" ] || fail "Required input '$name' is empty."
}

reject_newline() {
  local name="$1"
  local value="${2:-}"
  case "$value" in
    *$'\n'* | *$'\r'*) fail "Input '$name' must not contain newlines." ;;
  esac
}

add_mask() {
  local value="${1:-}"
  if [ -n "$value" ]; then
    printf '::add-mask::%s\n' "$value"
  fi
}

require_command() {
  local name="$1"
  command -v "$name" >/dev/null 2>&1 ||
    fail "Required command '$name' is not available on the runner."
}

set_env() {
  local name="$1"
  local value="$2"
  printf '%s=%s\n' "$name" "$value" >>"${GITHUB_ENV:?GITHUB_ENV is not set}"
}

set_output() {
  local name="$1"
  local value="$2"
  printf '%s=%s\n' "$name" "$value" >>"${GITHUB_OUTPUT:?GITHUB_OUTPUT is not set}"
}

resolve_workspace_path() {
  local path="$1"
  case "$path" in
    /*) printf '%s\n' "$path" ;;
    *) printf '%s/%s\n' "${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is not set}" "$path" ;;
  esac
}

ssh_exec() {
  ssh -T -F /dev/null \
    -p "$DEPLOY_ACTION_SSH_PORT" \
    -o BatchMode=yes \
    -o ConnectTimeout=15 \
    -o ServerAliveInterval=30 \
    -o ServerAliveCountMax=4 \
    -o IdentitiesOnly=yes \
    -o PreferredAuthentications=publickey \
    -o PubkeyAuthentication=yes \
    -o StrictHostKeyChecking="$DEPLOY_ACTION_HOST_KEY_CHECKING" \
    -o UserKnownHostsFile="$DEPLOY_ACTION_KNOWN_HOSTS_FILE" \
    -i "$DEPLOY_ACTION_SSH_KEY_FILE" \
    "$DEPLOY_ACTION_SSH_USER@$DEPLOY_ACTION_SSH_HOST" "$@"
}
