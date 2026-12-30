#!/usr/bin/env bash
# install-openbao.sh — install and start OpenBao on THIS machine (run as root).
# kcli runs it at first boot of the ca-openbao VM (lab.yml → scripts). Safe to re-run.
#
# Leaves OpenBao running but NOT initialised: the tutorial (openbao.html →
# "Hands-on") starts with Initialize + Unseal in the web UI.
#
#   UI:   https://ca-openbao:8200/ui      (https://192.168.123.13:8200/ui)
#   TLS:  self-signed cert for ca-openbao / its IP. Public copy, to trust on clients:
#         /etc/openbao/tls-public.crt
set -euo pipefail

V=${BAO_VERSION:-2.7.4}
SHA=${BAO_SHA256:-7798f67147dbde874f3169ded29fa1fb9978034a5eda2f03c190e2f8e4361816}
NAME=$(hostname -s)
IP=${BAO_IP:-$(hostname -I | awk '{print $1}')}
DEB=openbao_${V}_linux_amd64.deb

say() { echo "==> $*"; }

# --- 1. package (checksum-verified) ------------------------------------------------
if ! bao version 2>/dev/null | grep -q "v$V"; then
  say "installing OpenBao $V"
  apt-get update -qq && apt-get install -y -qq curl ca-certificates openssl jq >/dev/null
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/$DEB" "https://github.com/openbao/openbao/releases/download/v$V/$DEB"
  echo "$SHA  $tmp/$DEB" | sha256sum -c -
  apt-get install -y -qq "$tmp/$DEB" >/dev/null
  rm -rf "$tmp"
fi
bao version

# --- 2. TLS cert that matches the names clients use ----------------------------------
# (the package makes one for CN=OpenBao only, which no client can verify)
CRT=/opt/openbao/tls/tls.crt KEY=/opt/openbao/tls/tls.key
if ! openssl x509 -in "$CRT" -noout -ext subjectAltName 2>/dev/null | grep -q "IP Address:$IP"; then
  say "TLS cert for $NAME / $IP"
  install -d -o openbao -g openbao -m 700 /opt/openbao/tls
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1095 \
    -subj "/O=lab/CN=$NAME" \
    -addext "subjectAltName=DNS:$NAME,DNS:$NAME.labnet,DNS:localhost,IP:$IP,IP:127.0.0.1" \
    -keyout "$KEY" -out "$CRT" 2>/dev/null
  chown openbao:openbao "$CRT" "$KEY"; chmod 600 "$CRT" "$KEY"
fi
install -m 644 "$CRT" /etc/openbao/tls-public.crt                  # public, safe to copy
install -m 644 "$CRT" /usr/local/share/ca-certificates/openbao.crt  # this VM trusts itself
update-ca-certificates >/dev/null

# --- 3. config ------------------------------------------------------------------------
NEW=$(cat <<EOF
# written by install-openbao.sh
ui            = true
api_addr      = "https://$NAME:8200"
cluster_addr  = "https://$NAME:8201"

storage "pebbledb" {
  path = "/opt/openbao/data"
}

listener "tcp" {
  address       = "0.0.0.0:8200"
  tls_cert_file = "$CRT"
  tls_key_file  = "$KEY"
}

# audit devices are config-only in OpenBao 2.x (the API/UI refuse to add them)
audit "file" "to-file" {
  options {
    file_path = "/var/log/openbao/audit.log"
  }
}
EOF
)
if [[ "$(cat /etc/openbao/openbao.hcl 2>/dev/null)" != "$NEW" ]]; then
  say "writing /etc/openbao/openbao.hcl"
  printf '%s\n' "$NEW" >/etc/openbao/openbao.hcl
  chown openbao:openbao /etc/openbao/openbao.hcl
  RESTART=1
fi
install -d -o openbao -g openbao -m 750 /opt/openbao/data /var/log/openbao
echo "export BAO_ADDR=https://$NAME:8200" >/etc/profile.d/openbao.sh

# --- 4. service -----------------------------------------------------------------------
systemctl enable -q openbao
if [[ ${RESTART:-0} == 1 ]]; then systemctl restart openbao; else systemctl start openbao; fi

export BAO_ADDR=https://$NAME:8200
for _ in $(seq 1 30); do curl -fsS -o /dev/null "$BAO_ADDR/v1/sys/seal-status" && break; sleep 1; done
curl -fsS "$BAO_ADDR/v1/sys/seal-status" | jq -c '{initialized,sealed,version}'
say "OpenBao is up: https://$NAME:8200/ui  (https://$IP:8200/ui)"
