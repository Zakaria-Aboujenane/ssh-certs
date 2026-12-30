#!/usr/bin/env bash
# prepare-client.sh <to-server> — get a user certificate and trust the host CA,
# so `ssh <to-server>` works with certificates only (no authorized_keys, no
# "are you sure you want to continue connecting?" prompt).
#
# Run it ON THE CLIENT (ssh-client in this lab), as the person who will log in.
# The private key is made here and never leaves; only the .pub goes to the CA.
# Same steps as the guide (ssh-certificates.html → "End-to-end lab"):
#
#   1. make ~/.ssh/id_ed25519 if missing
#   2. send id_ed25519.pub to the CA machine over ssh, it signs with user_ca
#      and sends back id_ed25519-cert.pub (valid 8h, no agent/X11 forwarding)
#   3. fetch host_ca.pub and add one `@cert-authority <server names>` line to
#      ~/.ssh/known_hosts
#   4. add a `Host <alias>` block to ~/.ssh/config, then test the login
#
# Usage:
#   ./prepare-client.sh ssh-server                    # log in as alice
#   ./prepare-client.sh 192.168.123.11 --login bob --validity +1h
#   ./prepare-client.sh ssh-server --alias server     # then just: ssh server
#
# Options:
#   --login NAME     account on the server = cert principal  (default: alice)
#   --validity V     user cert validity for ssh-keygen -V    (default: +8h)
#   --alias NAME     Host alias written to ~/.ssh/config     (default: <to-server>)
#   --no-test        don't try the login at the end
#
# Environment:
#   CA_HOST    where the CA keys live, reached with ssh   (default: debian@ca)
#   CA_DIR     CA directory on CA_HOST                     (default: ~/ca)
#   SSH_OPTS   extra options when talking to CA_HOST
#
# Re-run it whenever the cert expires: it re-signs the same key.
set -euo pipefail

die() { echo "!! $*" >&2; exit 1; }
say() { echo "==> $*"; }

[[ $# -ge 1 && $1 != -* ]] || { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 1; }
SERVER=$1; shift

LOGIN=alice VALIDITY="+8h" ALIAS="" TEST=1
while [[ $# -gt 0 ]]; do
  case $1 in
    --login)    LOGIN=${2:?--login needs a name}; shift 2 ;;
    --validity) VALIDITY=${2:?--validity needs a value}; shift 2 ;;
    --alias)    ALIAS=${2:?--alias needs a name}; shift 2 ;;
    --no-test)  TEST=0; shift ;;
    *) die "unknown option: $1" ;;
  esac
done
[[ $LOGIN =~ ^[a-z_][a-z0-9_-]*$ ]] || die "bad login name: $LOGIN"
ALIAS=${ALIAS:-$SERVER}

CA_HOST=${CA_HOST:-debian@ca}
CA_DIR=${CA_DIR:-'~/ca'}
read -r -a OPTS <<<"${SSH_OPTS:--o StrictHostKeyChecking=accept-new -o ConnectTimeout=10}"
KEY=$HOME/.ssh/id_ed25519
CERT=$KEY-cert.pub
KEYID="$LOGIN@$(hostname -s)"

# --- 1. the user key pair (private half stays on this machine) ---------------
mkdir -p ~/.ssh; chmod 700 ~/.ssh
if [[ ! -f $KEY ]]; then
  say "creating $KEY"
  ssh-keygen -q -t ed25519 -N '' -C "$KEYID" -f "$KEY"
fi

# --- 2. CA signs the public key --------------------------------------------------
# stdin = our .pub, stdout = the cert. The CA dir is expanded on CA_HOST.
say "asking $CA_HOST to sign $KEY.pub  (id=$KEYID principal=$LOGIN validity=$VALIDITY)"
SIGN='set -e; d=$(mktemp -d); trap "rm -rf $d" EXIT; cat >"$d/k.pub"
ssh-keygen -q -s '"$CA_DIR"'/user_ca -I "$1" -n "$2" -V "$3" \
  -O no-x11-forwarding -O no-agent-forwarding -z "$(date +%s)" "$d/k.pub"
cat "$d/k-cert.pub"'
NEWCERT=$(ssh "${OPTS[@]}" "$CA_HOST" "bash -c $(printf %q "$SIGN") sign $(printf '%q ' "$KEYID" "$LOGIN" "$VALIDITY")" <"$KEY.pub") \
  || die "signing failed on $CA_HOST (does $CA_DIR/user_ca exist? run prepare-server.sh there first)"
[[ $NEWCERT == ssh-ed25519-cert-v01@openssh.com\ * ]] || die "CA returned something that isn't a cert"
printf '%s\n' "$NEWCERT" >"$CERT"; chmod 644 "$CERT"
ssh-keygen -L -f "$CERT" | sed 's/^/    /'

# --- 3. trust the host CA for this server's names --------------------------------
HOSTCA=$(ssh "${OPTS[@]}" "$CA_HOST" "cat $CA_DIR/host_ca.pub") || die "cannot read host_ca.pub on $CA_HOST"
[[ $HOSTCA == ssh-* ]] || die "bad host_ca.pub from $CA_HOST"
IP=$(getent ahostsv4 "$SERVER" 2>/dev/null | awk 'NR==1{print $1}')
PATTERN=$(printf '%s\n' "$SERVER" "$IP" | grep -v '^$' | awk '!s[$0]++' | paste -sd, -)
LINE="@cert-authority $PATTERN $HOSTCA"
touch ~/.ssh/known_hosts; chmod 644 ~/.ssh/known_hosts
# drop old plain-key (TOFU) entries for this server so the cert is what gets checked
for h in ${PATTERN//,/ }; do ssh-keygen -q -R "$h" >/dev/null 2>&1 || true; done
if grep -qxF "$LINE" ~/.ssh/known_hosts; then
  say "known_hosts already trusts host_ca for $PATTERN"
else
  say "known_hosts: trusting host_ca for $PATTERN"
  printf '%s\n' "$LINE" >>~/.ssh/known_hosts
fi

# --- 4. ~/.ssh/config block ------------------------------------------------------
touch ~/.ssh/config; chmod 600 ~/.ssh/config
if grep -qE "^Host[[:space:]]+$ALIAS([[:space:]]|$)" ~/.ssh/config; then
  say "~/.ssh/config already has 'Host $ALIAS' (left unchanged)"
else
  say "~/.ssh/config: adding 'Host $ALIAS'"
  cat >>~/.ssh/config <<CFG

# added by prepare-client.sh — certificate login
Host $ALIAS
  HostName              $SERVER
  User                  $LOGIN
  IdentityFile          ~/.ssh/id_ed25519
  CertificateFile       ~/.ssh/id_ed25519-cert.pub
  IdentitiesOnly        yes
  StrictHostKeyChecking yes
CFG
fi

# --- test --------------------------------------------------------------------------
if [[ $TEST == 1 ]]; then
  say "testing: ssh $ALIAS"
  if ssh -o BatchMode=yes "$ALIAS" 'echo "   hello from $(uname -n) as $(whoami)"'; then
    say "done. log in with: ssh $ALIAS   (cert expires: re-run this script)"
  else
    die "login failed. debug with: ssh -v $ALIAS   and on the server: journalctl -u ssh"
  fi
else
  say "done. log in with: ssh $ALIAS"
fi
