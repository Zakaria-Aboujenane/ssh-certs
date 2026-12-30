#!/usr/bin/env bash
# install-bao-cli.sh — install ONLY the `bao` command-line client (no server, no service)
# and point it at ca-openbao. For ssh-server, ssh-client, or any Linux box.
#
#   sudo ./install-bao-cli.sh [tls-public.crt]
#
# tls-public.crt = ca-openbao's public HTTPS cert (scp it from
# ca-openbao:/etc/openbao/tls-public.crt). Given → added to the system trust store, so
# `bao` and `curl` verify https://ca-openbao:8200 without -k / BAO_SKIP_VERIFY.
#
# Env: BAO_VERSION (2.7.4), BAO_SHA256 (of the linux_amd64 tar.gz),
#      BAO_ADDR (https://ca-openbao:8200), PREFIX (/usr/local/bin)
set -euo pipefail

V=${BAO_VERSION:-2.7.4}
SHA=${BAO_SHA256:-07da74902ea02b35acf06dd5e446e02fd8dd982f82ca06a0ae6c4e27a38d0cd4}
ADDR=${BAO_ADDR:-https://ca-openbao:8200}
PREFIX=${PREFIX:-/usr/local/bin}
TGZ=openbao_${V}_linux_amd64.tar.gz
CRT=${1:-}

say() { echo "==> $*"; }
[[ $EUID == 0 ]] || { echo "!! run with sudo" >&2; exit 1; }
[[ $(uname -m) == x86_64 ]] || { echo "!! this script fetches the amd64 build; edit TGZ for $(uname -m)" >&2; exit 1; }

# --- 1. the binary (checksum-verified) -----------------------------------------------
if "$PREFIX/bao" version 2>/dev/null | grep -q "v$V"; then
  say "bao $V already in $PREFIX"
else
  say "downloading OpenBao CLI $V"
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  curl -fsSL -o "$tmp/$TGZ" "https://github.com/openbao/openbao/releases/download/v$V/$TGZ"
  (cd "$tmp" && echo "$SHA  $TGZ" | sha256sum -c -)
  tar -xzf "$tmp/$TGZ" -C "$tmp" bao
  install -m 755 "$tmp/bao" "$PREFIX/bao"
fi

# --- 2. trust ca-openbao's HTTPS cert ------------------------------------------------
if [[ -n $CRT ]]; then
  openssl x509 -in "$CRT" -noout -subject >/dev/null || { echo "!! $CRT is not a PEM certificate" >&2; exit 1; }
  if command -v update-ca-certificates >/dev/null; then          # Debian / Ubuntu
    install -m 644 "$CRT" /usr/local/share/ca-certificates/openbao.crt
    update-ca-certificates >/dev/null
  elif command -v trust >/dev/null; then                           # Arch / Fedora (p11-kit)
    trust anchor --store "$CRT"
  else
    echo "!! no trust-store tool found; set BAO_CACERT=$CRT instead" >&2
  fi
  say "trusted $(openssl x509 -in "$CRT" -noout -subject)"
fi

# --- 3. default address for every login shell ---------------------------------------
echo "export BAO_ADDR=$ADDR" >/etc/profile.d/openbao.sh
say "BAO_ADDR=$ADDR (in /etc/profile.d/openbao.sh; new shells pick it up)"

"$PREFIX/bao" version
BAO_ADDR=$ADDR "$PREFIX/bao" status 2>&1 | grep -E '^(Initialized|Sealed|Version)' \
  || echo "!! cannot reach $ADDR (name in /etc/hosts? cert trusted?)"
