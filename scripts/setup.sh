#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=scripts/common.sh
source "$script_dir/common.sh"

[ "${RUNNER_OS:-Linux}" = "Linux" ] ||
  fail "This action only supports Linux runners (RUNNER_OS=${RUNNER_OS:-unset})."
: "${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is not set}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
: "${RUNNER_TEMP:?RUNNER_TEMP is not set}"

artifacts_input="${DEPLOY_ACTION_ARTIFACTS_DIR:-./deploy-artifacts}"
level="${DEPLOY_ACTION_COMPRESSION_LEVEL:-3}"
endpoint="${DEPLOY_ACTION_S3_ENDPOINT:-}"
bucket="${DEPLOY_ACTION_S3_BUCKET:-}"
access_key_id="${DEPLOY_ACTION_S3_ACCESS_KEY_ID:-}"
secret_access_key="${DEPLOY_ACTION_S3_SECRET_ACCESS_KEY:-}"
region="${DEPLOY_ACTION_S3_REGION:-}"
provider="${DEPLOY_ACTION_S3_PROVIDER:-Other}"
force_path_style="${DEPLOY_ACTION_S3_FORCE_PATH_STYLE:-}"
key_prefix="${DEPLOY_ACTION_S3_KEY_PREFIX:-}"
extra_config="${DEPLOY_ACTION_RCLONE_EXTRA_CONFIG:-}"
rclone_version="${DEPLOY_ACTION_RCLONE_VERSION:-v1.76.0}"
ssh_host="${DEPLOY_ACTION_SSH_HOST:-}"
ssh_port="${DEPLOY_ACTION_SSH_PORT:-22}"
ssh_user="${DEPLOY_ACTION_SSH_USER:-}"
ssh_private_key="${DEPLOY_ACTION_SSH_PRIVATE_KEY:-}"
ssh_key_passphrase="${DEPLOY_ACTION_SSH_KEY_PASSPHRASE:-}"
ssh_known_hosts="${DEPLOY_ACTION_SSH_KNOWN_HOSTS:-}"
remote_deploy_root="${DEPLOY_ACTION_REMOTE_DEPLOY_ROOT:-~/deploy-artifacts}"
keep_remote_archive="${DEPLOY_ACTION_KEEP_REMOTE_ARCHIVE:-false}"
deploy_script_input="${DEPLOY_ACTION_DEPLOY_SCRIPT:-}"
deploy_command_input="${DEPLOY_ACTION_DEPLOY_COMMAND:-}"

# ---------------------------------------------------------------------------
# Validate inputs. Action metadata "required: true" is not enforced by GitHub.
# ---------------------------------------------------------------------------
require_value "artifacts-dir" "$artifacts_input"
require_value "s3-endpoint" "$endpoint"
require_value "s3-bucket" "$bucket"
require_value "s3-access-key-id" "$access_key_id"
require_value "s3-secret-access-key" "$secret_access_key"
require_value "ssh-host" "$ssh_host"
require_value "ssh-user" "$ssh_user"
require_value "ssh-private-key" "$ssh_private_key"
require_value "remote-deploy-root" "$remote_deploy_root"

reject_newline "artifacts-dir" "$artifacts_input"
reject_newline "s3-endpoint" "$endpoint"
reject_newline "s3-bucket" "$bucket"
reject_newline "s3-access-key-id" "$access_key_id"
reject_newline "s3-secret-access-key" "$secret_access_key"
reject_newline "s3-region" "$region"
reject_newline "s3-provider" "$provider"
reject_newline "s3-key-prefix" "$key_prefix"
reject_newline "ssh-host" "$ssh_host"
reject_newline "ssh-user" "$ssh_user"
reject_newline "ssh-key-passphrase" "$ssh_key_passphrase"
reject_newline "remote-deploy-root" "$remote_deploy_root"

case "$ssh_host" in
  -*) fail "Input 'ssh-host' must not start with '-'." ;;
  *[[:space:]]*) fail "Input 'ssh-host' must not contain whitespace." ;;
esac
case "$ssh_user" in
  -*) fail "Input 'ssh-user' must not start with '-'." ;;
  *[[:space:]]* | *@*) fail "Input 'ssh-user' must not contain whitespace or '@'." ;;
esac
case "$bucket" in
  */* | *:*) fail "Input 's3-bucket' must not contain '/' or ':'." ;;
esac

[[ "$level" =~ ^([1-9]|1[0-9])$ ]] ||
  fail "Input 'compression-level' must be an integer between 1 and 19."
[[ "$provider" =~ ^[A-Za-z0-9]+$ ]] ||
  fail "Input 's3-provider' must contain only letters and digits."
case "$force_path_style" in
  "" | true | false) ;;
  *) fail "Input 's3-force-path-style' must be empty, 'true', or 'false'." ;;
esac
case "$keep_remote_archive" in
  true | false) ;;
  *) fail "Input 'keep-remote-archive' must be 'true' or 'false'." ;;
esac
[[ "$rclone_version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  fail "Input 'rclone-version' must look like v1.76.0."

case "$ssh_port" in
  "" | *[!0-9]*) fail "Input 'ssh-port' must be a number." ;;
esac
[ "${#ssh_port}" -le 5 ] || fail "Input 'ssh-port' is out of range."
ssh_port_num=$((10#$ssh_port))
if [ "$ssh_port_num" -lt 1 ] || [ "$ssh_port_num" -gt 65535 ]; then
  fail "Input 'ssh-port' must be between 1 and 65535."
fi
ssh_port="$ssh_port_num"

if [ -n "$deploy_script_input" ] && [ -n "$deploy_command_input" ]; then
  fail "Provide exactly one of 'deploy-script' and 'deploy-command', not both."
fi
if [ -z "$deploy_script_input" ] && [ -z "$deploy_command_input" ]; then
  fail "One of 'deploy-script' or 'deploy-command' is required."
fi
if [ -n "$deploy_script_input" ]; then
  deploy_mode="script"
else
  deploy_mode="command"
fi

artifacts_abs="$(resolve_workspace_path "$artifacts_input")"
[ -d "$artifacts_abs" ] ||
  fail "Artifacts directory does not exist: $artifacts_abs"
artifacts_abs="$(cd -- "$artifacts_abs" && pwd -P)"

script_abs=""
if [ "$deploy_mode" = "script" ]; then
  reject_newline "deploy-script" "$deploy_script_input"
  script_abs="$(resolve_workspace_path "$deploy_script_input")"
  if [ ! -f "$script_abs" ] || [ ! -r "$script_abs" ]; then
    fail "deploy-script is not a readable file: $script_abs"
  fi
  script_abs="$(cd -- "$(dirname -- "$script_abs")" && pwd -P)/$(basename -- "$script_abs")"
fi

# Mask single-line secrets. The private key is never printed.
add_mask "$secret_access_key"
add_mask "$ssh_key_passphrase"

# ---------------------------------------------------------------------------
# Install rclone if the runner does not already provide it.
# ---------------------------------------------------------------------------
install_rclone() {
  local version="$1"
  local state_dir="$2"
  local bin_dir="$3"
  local arch
  local tmp
  local zip
  local expected
  local actual

  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64 | arm64) arch="arm64" ;;
    *) fail "Unsupported runner architecture: $(uname -m)" ;;
  esac

  require_command curl
  require_command unzip
  require_command sha256sum

  tmp="$state_dir/rclone-download"
  zip="rclone-${version}-linux-${arch}.zip"
  rm -rf "$tmp"
  mkdir -p "$tmp"

  info "Installing rclone $version ($arch) into $bin_dir"
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 \
    -o "$tmp/$zip" "https://downloads.rclone.org/${version}/${zip}" ||
    fail "Failed to download rclone from downloads.rclone.org."
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 \
    -o "$tmp/SHA256SUMS" "https://downloads.rclone.org/${version}/SHA256SUMS" ||
    fail "Failed to download rclone SHA256SUMS."

  expected="$(awk -v f="$zip" '$2 == f { print $1; exit }' "$tmp/SHA256SUMS")"
  [ -n "$expected" ] || fail "No SHA256 entry found for $zip."
  actual="$(sha256sum "$tmp/$zip" | awk '{ print $1 }')"
  [ "$expected" = "$actual" ] || fail "rclone download checksum mismatch."

  unzip -q -o "$tmp/$zip" -d "$tmp/extract" ||
    fail "Failed to extract the rclone archive."
  cp "$tmp/extract/rclone-${version}-linux-${arch}/rclone" "$bin_dir/rclone" ||
    fail "The downloaded rclone archive does not contain the expected binary."
  chmod 0755 "$bin_dir/rclone"
  printf '%s\n' "$bin_dir" >>"${GITHUB_PATH:?GITHUB_PATH is not set}"
  export PATH="$bin_dir:$PATH"
  rm -rf "$tmp"
  info "Installed $(rclone version | sed -n '1p')"
}

ensure_rclone() {
  local version="$1"
  local state_dir="$2"
  local bin_dir="$3"
  local current

  if command -v rclone >/dev/null 2>&1; then
    current="$(rclone version 2>/dev/null | sed -n '1p' || true)"
    info "Using preinstalled rclone: ${current:-unknown version}"
    return 0
  fi
  install_rclone "$version" "$state_dir" "$bin_dir"
}

require_command bash
require_command ssh
require_command ssh-keygen
require_command tar
require_command zstd
require_command sha256sum
require_command find
require_command base64

umask 077
base_dir="$RUNNER_TEMP/deploy-action"
bin_dir="$base_dir/bin"
state_dir="$base_dir/state"
mkdir -p "$base_dir" "$bin_dir"
chmod 700 "$base_dir"
rm -rf "$state_dir"
mkdir -p "$state_dir"
chmod 700 "$state_dir"

ensure_rclone "$rclone_version" "$state_dir" "$bin_dir"

# ---------------------------------------------------------------------------
# Deployment id and object key.
# ---------------------------------------------------------------------------
if command -v uuidgen >/dev/null 2>&1; then
  uuid="$(uuidgen | tr -d '\r' | tr '[:upper:]' '[:lower:]')"
elif [ -r /proc/sys/kernel/random/uuid ]; then
  uuid="$(tr -d '\r' </proc/sys/kernel/random/uuid)"
else
  fail "Unable to generate a UUID: neither uuidgen nor /proc/sys/kernel/random/uuid is available."
fi

[[ "$uuid" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] ||
  fail "Generated UUID has an unexpected format: $uuid"

while [ "${key_prefix#/}" != "$key_prefix" ]; do
  key_prefix="${key_prefix#/}"
done
while [ "${key_prefix%/}" != "$key_prefix" ]; do
  key_prefix="${key_prefix%/}"
done
object_key="${key_prefix:+$key_prefix/}${GITHUB_REPOSITORY}/${uuid}.tar.zst"

# ---------------------------------------------------------------------------
# Temporary rclone config and SSH material (mode 600, removed by cleanup).
# ---------------------------------------------------------------------------
endpoint="${endpoint%/}"
[ -n "$endpoint" ] || fail "Input 's3-endpoint' must not be empty."
rclone_config="$state_dir/rclone.conf"
{
  printf '[deployoss]\n'
  printf 'type = s3\n'
  printf 'provider = %s\n' "$provider"
  printf 'env_auth = false\n'
  printf 'access_key_id = %s\n' "$access_key_id"
  printf 'secret_access_key = %s\n' "$secret_access_key"
  printf 'endpoint = %s\n' "$endpoint"
  if [ -n "$region" ]; then
    printf 'region = %s\n' "$region"
  fi
  if [ -n "$force_path_style" ]; then
    printf 'force_path_style = %s\n' "$force_path_style"
  fi
  if [ -n "$extra_config" ]; then
    printf '%s\n' "$extra_config"
  fi
} >"$rclone_config"
chmod 600 "$rclone_config"

ssh_key_file="$state_dir/ssh_key"
printf '%s\n' "$ssh_private_key" | tr -d '\r' >"$ssh_key_file"
chmod 600 "$ssh_key_file"
[ -s "$ssh_key_file" ] || fail "Input 'ssh-private-key' is empty."
ssh-keygen -l -f "$ssh_key_file" </dev/null >/dev/null 2>&1 ||
  fail "Input 'ssh-private-key' is not a valid SSH private key."

known_hosts_file="$state_dir/known_hosts"
if [ -n "$ssh_known_hosts" ]; then
  printf '%s\n' "$ssh_known_hosts" | tr -d '\r' >"$known_hosts_file"
  host_key_checking="yes"
else
  : >"$known_hosts_file"
  host_key_checking="accept-new"
  warning "ssh-known-hosts was not provided; the host key will be trusted on first use (StrictHostKeyChecking=accept-new)."
fi
chmod 600 "$known_hosts_file"

if [ -n "$ssh_key_passphrase" ]; then
  require_command ssh-agent
  require_command ssh-add
  eval "$(ssh-agent -s)" >/dev/null
  [ -n "${SSH_AGENT_PID:-}" ] || fail "Failed to start ssh-agent."
  # Record the agent before touching the key so cleanup can always find it.
  set_env SSH_AUTH_SOCK "$SSH_AUTH_SOCK"
  set_env SSH_AGENT_PID "$SSH_AGENT_PID"
  set_env DEPLOY_ACTION_AGENT_PID "$SSH_AGENT_PID"
  askpass_file="$state_dir/askpass.sh"
  cat >"$askpass_file" <<'ASKPASS'
#!/usr/bin/env bash
printf '%s\n' "${DEPLOY_ACTION_SSH_KEY_PASSPHRASE}"
ASKPASS
  chmod 700 "$askpass_file"
  if ! DEPLOY_ACTION_SSH_KEY_PASSPHRASE="$ssh_key_passphrase" \
    SSH_ASKPASS="$askpass_file" \
    SSH_ASKPASS_REQUIRE=force \
    DISPLAY="${DISPLAY:-:0}" \
    ssh-add "$ssh_key_file" </dev/null >/dev/null; then
    kill "$SSH_AGENT_PID" >/dev/null 2>&1 || true
    fail "Failed to unlock the SSH private key with the provided passphrase."
  fi
fi

# ---------------------------------------------------------------------------
# Persist non-secret state for later composite steps and expose outputs.
# ---------------------------------------------------------------------------
set_env DEPLOY_ACTION_STATE_DIR "$state_dir"
set_env DEPLOY_ACTION_RCLONE_CONFIG "$rclone_config"
set_env DEPLOY_ACTION_SSH_KEY_FILE "$ssh_key_file"
set_env DEPLOY_ACTION_KNOWN_HOSTS_FILE "$known_hosts_file"
set_env DEPLOY_ACTION_HOST_KEY_CHECKING "$host_key_checking"
set_env DEPLOY_ACTION_SSH_HOST "$ssh_host"
set_env DEPLOY_ACTION_SSH_PORT "$ssh_port"
set_env DEPLOY_ACTION_SSH_USER "$ssh_user"
set_env DEPLOY_ACTION_REMOTE_ROOT "$remote_deploy_root"
set_env DEPLOY_ACTION_UUID "$uuid"
set_env DEPLOY_ACTION_OBJECT_KEY "$object_key"
set_env DEPLOY_ACTION_S3_BUCKET "$bucket"
set_env DEPLOY_ACTION_KEEP_ARCHIVE "$keep_remote_archive"
set_env DEPLOY_ACTION_MODE "$deploy_mode"
set_env DEPLOY_ACTION_ARTIFACTS_ABS "$artifacts_abs"
set_env DEPLOY_ACTION_COMPRESSION_LEVEL "$level"
if [ "$deploy_mode" = "script" ]; then
  set_env DEPLOY_ACTION_DEPLOY_SCRIPT_FILE "$script_abs"
fi

set_output "uuid" "$uuid"
set_output "object-key" "$object_key"

info "Deployment id: $uuid"
info "Object key: $object_key"
info "Target: ${ssh_user}@${ssh_host}:${ssh_port}"
