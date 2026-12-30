#!/usr/bin/env bash
# prepare-server.sh <server-ip | host> — make a server accept SSH certificates.
#
# Run it ON THE CA MACHINE (the `ca` VM in this lab). The CA private keys stay
# here; only public keys and certificates travel. Same steps as the guide
# (ssh-certificates.html → "End-to-end lab"):
#
#   1. make ~/ca/host_ca and ~/ca/user_ca if they don't exist yet
#   2. pull the server's public host key, sign it with host_ca (-h)
#   3. push the host cert + user_ca.pub to the server
#   4. on the server (sudo): install them, create the login user(s) with a
#      locked password, write auth_principals/<user>, an empty KRL, the sshd
#      drop-in 10-certs.conf, check it with `sshd -t`, restart sshd
#
# Usage:
#   ./prepare-server.sh ssh-server
#   ./prepare-server.sh 192.168.123.11 --user alice --user bob
#   ./prepare-server.sh ssh-server --strict      # certificates ONLY (like the guide)
#
# Options:
#   --user NAME     login account that certs may act as (repeatable, default: alice)
#   --names LIST    extra host-cert principals, comma separated (DNS names, IPs)
#   --validity V    host cert validity for ssh-keygen -V   (default: +52w)
#   --strict        AuthorizedKeysFile none + no passwords: certs are the only way in.
#                   WARNING: your current admin login (e.g. debian + kcli key) stops
#                   working too, unless you later log in with a cert for that account.
#
# Environment:
#   SSH_USER   admin account used to reach the server, needs sudo   (default: debian)
#   CA_DIR     where host_ca / user_ca live                          (default: ~/ca)
#   SSH_OPTS   extra options for ssh/scp
set -euo pipefail

die() { echo "!! $*" >&2; exit 1; }
say() { echo "==> $*"; }

[[ $# -ge 1 && $1 != -* ]] || { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 1; }
TARGET=$1; shift

USERS=() EXTRA_NAMES="" VALIDITY="+52w" STRICT=0
while [[ $# -gt 0 ]]; do
  case $1 in
    --user)     USERS+=("${2:?--user needs a name}"); shift 2 ;;
    --names)    EXTRA_NAMES=${2:?--names needs a list}; shift 2 ;;
    --validity) VALIDITY=${2:?--validity needs a value}; shift 2 ;;
    --strict)   STRICT=1; shift ;;
    *) die "unknown option: $1" ;;
  esac
done
[[ ${#USERS[@]} -gt 0 ]] || USERS=(alice)
for u in "${USERS[@]}"; do [[ $u =~ ^[a-z_][a-z0-9_-]*$ ]] || die "bad user name: $u"; done

SSH_USER=${SSH_USER:-debian}
CA_DIR=${CA_DIR:-$HOME/ca}
read -r -a OPTS <<<"${SSH_OPTS:--o StrictHostKeyChecking=accept-new -o ConnectTimeout=10}"
REMOTE="$SSH_USER@$TARGET"
command -v ssh-keygen >/dev/null || die "ssh-keygen not found (apt-get install openssh-client)"

# --- 1. the two CAs (private halves never leave this machine) ---------------
mkdir -p "$CA_DIR"; chmod 700 "$CA_DIR"
for ca in host_ca user_ca; do
  if [[ ! -f $CA_DIR/$ca ]]; then
    say "creating CA $CA_DIR/$ca"
    ssh-keygen -q -t ed25519 -N '' -C "$ca@$(hostname -s)" -f "$CA_DIR/$ca"
  fi
  ssh-keygen -l -f "$CA_DIR/$ca.pub"
done

# --- 2. fetch the host key and the names the server answers to ---------------
say "reading host key and names from $REMOTE"
INFO=$(ssh "${OPTS[@]}" "$REMOTE" \
  'cat /etc/ssh/ssh_host_ed25519_key.pub; echo "##"; hostname -s; hostname -f 2>/dev/null; hostname -I 2>/dev/null' ) \
  || die "cannot ssh to $REMOTE (set SSH_USER, or copy a key there first)"
HOSTPUB=$(sed -n '1,/^##$/p' <<<"$INFO" | sed '$d')
[[ $HOSTPUB == ssh-ed25519\ * ]] || die "no ed25519 host key on $TARGET (is openssh-server installed?)"
read -r -a FOUND <<<"$(sed -n '/^##$/,$p' <<<"$INFO" | sed 1d | tr '\n' ' ')"

# principals = what clients will dial: the argument, short/long hostname, IPs, extras
PRINC=$(printf '%s\n' "$TARGET" "${FOUND[@]}" ${EXTRA_NAMES//,/ } | grep -v '^$' | grep -v '^127\.' | grep -v ':' | awk '!s[$0]++' | paste -sd, -)
HOSTID=${FOUND[0]:-$TARGET}

# --- 3. sign it -----------------------------------------------------------------
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
printf '%s\n' "$HOSTPUB" >"$WORK/ssh_host_ed25519_key.pub"
say "signing host key: id=$HOSTID principals=$PRINC validity=$VALIDITY"
ssh-keygen -q -s "$CA_DIR/host_ca" -h -I "$HOSTID" -n "$PRINC" -V "$VALIDITY" \
  "$WORK/ssh_host_ed25519_key.pub"
ssh-keygen -L -f "$WORK/ssh_host_ed25519_key-cert.pub" | sed 's/^/    /'

# --- 4. install everything on the server (one sudo script over ssh) -------------
say "configuring sshd on $TARGET (users: ${USERS[*]}, strict=$STRICT)"
REMOTE_SCRIPT=$(cat <<'EOS'
set -euo pipefail
HOSTCERT=$1 USERCA=$2 STRICT=$3; shift 3
command -v sshd >/dev/null || { apt-get update -qq && apt-get install -y -qq openssh-server; }

install -m 644 /dev/stdin /etc/ssh/ssh_host_ed25519_key-cert.pub <<<"$HOSTCERT"
install -m 644 /dev/stdin /etc/ssh/user_ca.pub                   <<<"$USERCA"
install -d -m 755 /etc/ssh/auth_principals
for u in "$@"; do
  id "$u" >/dev/null 2>&1 || { useradd -m -s /bin/bash "$u"; passwd -l "$u" >/dev/null; echo "   created user $u (password locked)"; }
  install -m 644 /dev/stdin "/etc/ssh/auth_principals/$u" <<<"$u"
done
# keep existing revocations; only create an empty KRL the first time
[ -f /etc/ssh/revoked_keys ] || ssh-keygen -q -k -f /etc/ssh/revoked_keys

CONF=/etc/ssh/sshd_config.d/10-certs.conf
[ -f "$CONF" ] && cp -p "$CONF" "$CONF.bak"
{
  echo "# written by prepare-server.sh — SSH certificates (see ssh-certificates.html)"
  echo "HostKey                  /etc/ssh/ssh_host_ed25519_key"
  echo "HostCertificate          /etc/ssh/ssh_host_ed25519_key-cert.pub"
  echo "TrustedUserCAKeys        /etc/ssh/user_ca.pub"
  echo "AuthorizedPrincipalsFile /etc/ssh/auth_principals/%u"
  echo "RevokedKeys              /etc/ssh/revoked_keys"
  echo "LogLevel                 VERBOSE"
  if [ "$STRICT" = 1 ]; then
    echo "AuthorizedKeysFile       none"
    echo "PasswordAuthentication   no"
    echo "KbdInteractiveAuthentication no"
  fi
} >"$CONF"

if ! sshd -t; then
  echo "!! sshd -t failed, restoring previous config" >&2
  if [ -f "$CONF.bak" ]; then mv "$CONF.bak" "$CONF"; else rm -f "$CONF"; fi
  exit 1
fi
rm -f "$CONF.bak"
systemctl restart ssh 2>/dev/null || systemctl restart sshd
echo "   sshd restarted with $CONF"
EOS
)
q() { printf '%q ' "$@"; }
ssh "${OPTS[@]}" "$REMOTE" "sudo -n bash -c $(q "$REMOTE_SCRIPT") prepare $(q \
  "$(cat "$WORK/ssh_host_ed25519_key-cert.pub")" "$(cat "$CA_DIR/user_ca.pub")" "$STRICT" "${USERS[@]}")" \
  || die "remote setup failed (does $SSH_USER have passwordless sudo on $TARGET?)"

cat <<DONE

==> $TARGET is ready.
    host cert principals : $PRINC
    accepts user certs   : signed by $CA_DIR/user_ca.pub, for: ${USERS[*]}
    next, on the client  : ./prepare-client.sh $TARGET
    revoke later         : ssh-keygen -k -u -f revoked_keys -s $CA_DIR/user_ca.pub <cert>  then copy to /etc/ssh/revoked_keys
DONE
