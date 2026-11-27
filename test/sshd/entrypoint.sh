#!/usr/bin/env bash
set -euo pipefail

: "${AUTHORIZED_KEYS:?AUTHORIZED_KEYS must contain the e2e public key}"

install -d -m 0700 -o deployer -g deployer /home/deployer/.ssh
printf '%s\n' "$AUTHORIZED_KEYS" >/home/deployer/.ssh/authorized_keys
chown deployer:deployer /home/deployer/.ssh/authorized_keys
chmod 0600 /home/deployer/.ssh/authorized_keys

ssh-keygen -A
mkdir -p /run/sshd

exec /usr/sbin/sshd -D -e -p 2222 \
  -o PermitRootLogin=no \
  -o PasswordAuthentication=no \
  -o KbdInteractiveAuthentication=no \
  -o PubkeyAuthentication=yes \
  -o UsePAM=no \
  -o AllowUsers=deployer
