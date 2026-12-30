#!/usr/bin/env bash
# init.sh — bring the kcli lab up from lab.yml (idempotent). Run: ./init.sh
#
# Prereqs (one-time, need sudo — see README): libvirt + kcli installed, and ufw
# must allow the lab bridge (this script prints the exact command if IPs don't appear).
set -euo pipefail
cd "$(dirname "$0")"

export LIBVIRT_DEFAULT_URI="qemu:///system"
KCLI="$HOME/.kcli-venv/bin/kcli"; command -v "$KCLI" >/dev/null 2>&1 || KCLI=kcli
PLAN=lab
IMAGE=debian12
NET=labnet

"$KCLI" version >/dev/null 2>&1 || {
  echo "kcli not found. install it:  python -m venv ~/.kcli-venv && ~/.kcli-venv/bin/pip install kcli"; exit 1; }

echo "==> ensure image '$IMAGE' is present"
"$KCLI" list images 2>/dev/null | grep -qw "$IMAGE" || "$KCLI" download image "$IMAGE"

echo "==> build plan '$PLAN' from lab.yml (creates the network + only missing VMs)"
"$KCLI" create plan -f lab.yml "$PLAN"

# the lab network gets its own libvirt bridge; ufw must allow it for DHCP/host access
BR=$(virsh net-info "$NET" 2>/dev/null | awk '/Bridge:/{print $2}')
echo "==> lab network '$NET' is on bridge: ${BR:-unknown}"

echo "==> waiting for DHCP IPs (up to ~3 min)"
for i in $(seq 1 18); do
  sleep 10
  if "$KCLI" list vm | grep -q '192\.168\.123'; then break; fi
  printf '.'
done
echo

"$KCLI" list vm

if ! "$KCLI" list vm | grep -q '192\.168\.123'; then
  cat <<WARN

!! No IPs yet. The firewall (ufw) is almost certainly dropping guest DHCP on bridge ${BR:-<bridge>}.
   Run this one-time (needs sudo), then re-run ./init.sh:
     sudo ufw allow in on ${BR:-<bridge>} && sudo ufw route allow in on ${BR:-<bridge>} && sudo ufw reload
WARN
fi
