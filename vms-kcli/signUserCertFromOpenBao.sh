#!/usr/bin/env bash
# Log in to OpenBao and get an SSH user certificate. Run on the client, without sudo; needs curl, jq.
# The OpenBao role must have the same name as the user (e.g. alice).
set -euo pipefail

read -rp  "OpenBao URL [https://ca-openbao:8200]: " URL
read -rp  "Username: " NAME
read -rsp "Password: " PASS; echo
URL=${URL:-https://ca-openbao:8200}
KEY=~/.ssh/id_ed25519

[[ -f $KEY ]] || ssh-keygen -t ed25519 -f "$KEY"

TOKEN=$(PASS=$PASS jq -n '{password: env.PASS}' \
  | curl -sS --fail-with-body --data @- "$URL/v1/auth/userpass/login/$NAME" \
  | jq -er '.auth.client_token // error(.errors | tostring)')

CERT=$(jq -n --arg n "$NAME" --rawfile k "$KEY.pub" '{valid_principals:$n, public_key:$k}' \
  | curl -sS --fail-with-body -H @<(echo "X-Vault-Token: $TOKEN") --data @- "$URL/v1/ssh-user-ca/sign/$NAME" \
  | jq -er '.data.signed_key // error(.errors | tostring)')

echo "$CERT" > "$KEY-cert.pub"
ssh-keygen -L -f "$KEY-cert.pub"
