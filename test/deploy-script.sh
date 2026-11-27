#!/usr/bin/env bash
# Executed on the e2e target host from the extracted deploy directory.
set -euo pipefail

echo "Deploying from: $PWD"
echo "DEPLOY_DIR=$DEPLOY_DIR"
echo "DEPLOY_UUID=$DEPLOY_UUID"
echo "DEPLOY_ROOT=$DEPLOY_ROOT"

[ -n "${DEPLOY_DIR:-}" ]
[ -n "${DEPLOY_UUID:-}" ]
[ -n "${DEPLOY_ROOT:-}" ]
[ "$PWD" = "$DEPLOY_DIR" ]
[ -f index.html ]
[ -f .hidden ]
[ -f assets/app.js ]
grep -q "hello-deploy" index.html
grep -q "hidden-file" .hidden

printf 'file-mode-ok\n' >"$DEPLOY_DIR/file.marker"
echo "repo-script deploy finished"
