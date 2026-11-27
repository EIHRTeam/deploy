#!/usr/bin/env bash
# Best-effort cleanup of temporary credentials. Never mask the original failure.
set -uo pipefail

if [ -n "${DEPLOY_ACTION_AGENT_PID:-}" ]; then
  kill "$DEPLOY_ACTION_AGENT_PID" >/dev/null 2>&1 || true
  # Do not let a later action invocation in the same job inherit a dead agent.
  if [ -n "${GITHUB_ENV:-}" ]; then
    printf 'SSH_AUTH_SOCK=\nSSH_AGENT_PID=\nDEPLOY_ACTION_AGENT_PID=\n' >>"$GITHUB_ENV" || true
  fi
fi

if [ -n "${RUNNER_TEMP:-}" ] && [ -d "$RUNNER_TEMP/deploy-action/state" ]; then
  rm -rf -- "$RUNNER_TEMP/deploy-action/state" || true
fi
