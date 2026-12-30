#!/usr/bin/env bash
# Sign this server's SSH host key with OpenBao. Run on the server; needs curl, jq, sudo.
set -euo pipefail

read -rp  "OpenBao URL [https://ca-openbao:8200]: " URL
read -rsp "OpenBao token: " TOKEN; echo
read -rp  "Principals [ssh-server,192.168.123.11]: " NAMES
URL=${URL:-https://ca-openbao:8200}
NAMES=${NAMES:-ssh-server,192.168.123.11}
KEY=/etc/ssh/ssh_host_ed25519_key

CERT=$(jq -n --arg n "$NAMES" --rawfile k "$KEY.pub" \
    '{cert_type:"host", valid_principals:$n, public_key:$k}' \
  | curl -sS --fail-with-body -H "X-Vault-Token: $TOKEN" --data @- "$URL/v1/ssh-host-ca/sign/hosts" \
  | jq -er '.data.signed_key // error(.errors | tostring)')

echo "$CERT" | sudo tee "$KEY-cert.pub" >/dev/null
ssh-keygen -L -f "$KEY-cert.pub"
sudo sshd -t
sudo systemctl restart ssh
