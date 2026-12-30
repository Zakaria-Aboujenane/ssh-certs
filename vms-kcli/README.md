# vms-kcli — 3 real VMs (ca, ssh-server, ssh-client) from one YAML

Everything is in **`lab.yml`**. Own network `labnet` (192.168.123.0/24), fixed IPs
`.10/.11/.12`, login `debian` / `lab`. Real libvirt/QEMU VMs → real ping.

## One-time setup
```bash
# 1. host packages (sudo)
sudo pacman -S --needed libvirt qemu-full dnsmasq
sudo systemctl enable --now libvirtd
sudo usermod -aG libvirt $USER        # then re-login / newgrp libvirt

# 2. kcli (user-space, no sudo)
python -m venv ~/.kcli-venv && ~/.kcli-venv/bin/pip install kcli

# 3. tell kcli to use a writable pool
mkdir -p ~/.kcli ~/vms/images
printf 'default:\n  pool: images\n' > ~/.kcli/config.yml
~/.kcli-venv/bin/kcli create pool -p ~/vms/images images
```

Put these in `~/.bashrc` so `kcli` just works:
```bash
export LIBVIRT_DEFAULT_URI=qemu:///system
export PATH="$HOME/.kcli-venv/bin:$PATH"
```

## Bring the lab up
```bash
cd ~/dev/ssh-certs/vms-kcli
./init.sh
```
First run, after the VMs appear, **allow the lab bridge through the firewall** (one-time):
```bash
sudo ufw allow in on labnet && sudo ufw route allow in on labnet && sudo ufw reload
```

## Use it
```bash
kcli list vm                 # VMs + IPs (ca .10 / ssh-server .11 / ssh-client .12)
ping 192.168.123.11          # real ICMP from your machine
kcli ssh ca                  # key login
kcli console -s ca           # password login: debian / lab   (exit: Ctrl+])
kcli scp f.txt ca:/tmp/      # copy host -> VM
```

## Change / grow / tear down
```bash
# edit lab.yml (copy a vm block, new name + new .ip), then:
kcli create plan -f lab.yml lab     # creates only what's missing
kcli delete plan lab                # remove everything
```

## ca-openbao — OpenBao as the CA (4th VM, 192.168.123.13)
Built by the same `./init.sh` from `lab.yml`. At first boot `openbao/install-openbao.sh`
installs OpenBao 2.7.4 (checksum-verified), HTTPS on :8200 with a self-signed cert for
`ca-openbao` / `192.168.123.13`, file audit log at `/var/log/openbao/audit.log`.
It is left **uninitialised** on purpose: the tutorial starts in the web UI.

- UI: https://192.168.123.13:8200/ui (accept the self-signed cert warning)
- Tutorial: `../openbao.html` → "Hands-on"
- Public TLS cert for clients: `/etc/openbao/tls-public.crt` on ca-openbao
- After every reboot OpenBao is **sealed**: unseal in the UI with 2 of the 3 keys
- Re-run the installer: `kcli ssh ca-openbao sudo bash /root/install-openbao.sh`
