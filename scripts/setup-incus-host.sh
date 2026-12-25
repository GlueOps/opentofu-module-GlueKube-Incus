#!/usr/bin/env bash
# Turns a fresh Debian 13 machine into the Incus host of one GlueKube cluster. Change the settings below if needed.
#
# With --reset-delete-everything it first deletes the cluster's VMs, disks, network and certificate, then sets Incus up again.
# There is no undo. Run "tofu destroy" before it: this doesn't clean up AutoGlue, DNS or the OpenTofu state.
#
# It updates Debian and reboots, unless the host already has VMs.
# It moves sshd to port 2222, because the module forwards port 22 to the bastion. Allow 2222 in the
# provider's firewall first. Afterwards /root/incus holds what OpenTofu needs to log in, the private key included.
set -euo pipefail

# Where the VM disks go. The folder must be empty or not exist yet.
VM_DISKS=/var/lib/gluekube-vm-disks
# The VMs' network, always a /24. It must match the module's incus_config.network_cidr.
NETWORK_CIDR=10.10.0.0/24
# The Incus project that holds the VMs. It must match the module's incus_config.project.
PROJECT=gluekube
SSH_PORT=2222
CLIENT_DIR=/root/incus
# Ubuntu's own image, because the one on Incus's image server lacks packages GlueKube needs. The checksum is in SHA256SUMS next to it.
IMAGE_URL=https://cloud-images.ubuntu.com/releases/noble/release-20261213/ubuntu-24.04-server-cloudimg-amd64.img
IMAGE_SHA256=ce8aacfc51dca2628edf87901336f21d0443bb9961d8523e727f33d76c2c77e2
IMAGE_ALIAS=ubuntu-24.04

die() { echo "ERROR: $*" >&2; exit 1; }
step() { echo "==> $*"; }

[[ $# -eq 0 || $* = --reset-delete-everything ]] || die "usage: $0 [--reset-delete-everything]"
[[ $NETWORK_CIDR = *.0/24 ]] || die "NETWORK_CIDR must look like 10.10.0.0/24"
[ "$(id -u)" -eq 0 ] || die "run as root"
# shellcheck source=/dev/null
. /etc/os-release
[ "$ID:$VERSION_ID" = debian:13 ] || die "needs Debian 13, this is $PRETTY_NAME"
[ -e /dev/kvm ] || die "/dev/kvm is missing: enable virtualization in the BIOS"
[ -s /root/.ssh/authorized_keys ] || die "root has no SSH key: add one first, because this turns password logins off"

if ! dpkg -s incus >/dev/null 2>&1; then
  step "Updating Debian and installing Incus"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  if [[ $(apt-cache policy incus) != *trixie-backports* ]]; then
    echo "deb http://deb.debian.org/debian trixie-backports main" >/etc/apt/sources.list.d/trixie-backports.list
    apt-get update -qq
  fi
  # apt upgrade brings fixes for 7.0 (LTS), never a newer series: that changes Incus's database and can't be undone.
  printf 'Package: incus*\nPin: version %s\nPin-Priority: %s\n\n' '7.0.*' 990 '*' -1 >/etc/apt/preferences.d/incus
  apt-get dist-upgrade -y -qq -o Dpkg::Options::=--force-confold >/dev/null
  # Only what VMs need: the recommended packages would add about 260 more.
  apt-get install -y -qq --no-install-recommends incus \
    apparmor curl dnsmasq-base gdisk genisoimage nftables openssl ovmf qemu-system-modules-spice qemu-utils >/dev/null
fi
incus admin waitready --timeout=60

if [ $# -eq 1 ]; then
  step "Deleting the cluster and its Incus setup"
  # Each part may be missing if an earlier run failed halfway. Incus asks for a yes even with --force.
  ! incus project show "$PROJECT" >/dev/null 2>&1 || incus project delete "$PROJECT" --force <<<yes
  ! incus network show gluekube0 >/dev/null 2>&1 || incus network delete gluekube0
  ! incus storage show vms >/dev/null 2>&1 || incus storage delete vms
  incus config trust list -f csv -c f | while read -r fingerprint; do incus config trust remove "$fingerprint"; done
  rm -rf "$CLIENT_DIR"
fi

if incus project show "$PROJECT" >/dev/null 2>&1; then
  step "Incus is already configured, leaving it as it is"
else
  mkdir -p "$VM_DISKS"
  [ -z "$(ls -A "$VM_DISKS")" ] || die "$VM_DISKS is not empty. If an earlier run failed halfway, add --reset-delete-everything"

  step "Configuring Incus with the VM disks in $VM_DISKS"
  # Leaves 4 GB for the host: when memory runs out, Linux kills a running VM.
  memory=$(awk '/^MemTotal/ {print int($2 / 1024) - 4096}' /proc/meminfo)
  # A full disk stops every VM, so new ones are refused before that. 5% is for images and the host itself.
  disk=$(df --output=avail -B1 "$VM_DISKS" | awk 'END {printf "%.0f", $1 * 0.95}')
  # The module expects these names.
  incus admin init --preseed <<EOF
config:
  core.https_address: ":8443"

storage_pools:
  - name: vms
    driver: dir
    config:
      source: $VM_DISKS

networks:
  - name: gluekube0
    type: bridge
    config:
      ipv4.address: ${NETWORK_CIDR%.*}.1/24
      ipv4.nat: "true"
      # The module reserves addresses below .200 for its VMs.
      ipv4.dhcp.ranges: ${NETWORK_CIDR%.*}.200-${NETWORK_CIDR%.*}.250
      ipv6.address: none

projects:
  - name: $PROJECT
    config:
      restricted: "true"
      # VMs only: a container could use a proxy device to reach the host's root Incus socket.
      limits.containers: "0"
      limits.memory: ${memory}MiB
      limits.disk: "$disk"
      restricted.devices.proxy: allow
      restricted.networks.access: gluekube0
      restricted.storage-pools.access: vms
EOF
fi

# Looks at what Incus trusts, not at the files: they may have been deleted here after copying them.
if ! incus config trust list -f csv | grep -q ',client,'; then
  step "Creating the client certificate in $CLIENT_DIR"
  mkdir -p "$CLIENT_DIR/servercerts"
  chmod 700 "$CLIENT_DIR"
  [ -s "$CLIENT_DIR/client.crt" ] || openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -nodes -days 3650 \
    -subj "/CN=$PROJECT" -keyout "$CLIENT_DIR/client.key" -out "$CLIENT_DIR/client.crt"
  cp /var/lib/incus/server.crt "$CLIENT_DIR/servercerts/host.crt"
  incus config trust add-certificate "$CLIENT_DIR/client.crt" --name "$PROJECT" --restricted --projects "$PROJECT"
fi

# Existing VMs never change with the image, so a newer one is only for new nodes.
if ! incus image alias list --project "$PROJECT" -f csv | grep -q "^$IMAGE_ALIAS,"; then
  step "Importing Ubuntu 24.04"
  dir=$(mktemp -d)
  curl -fsS "$IMAGE_URL" -o "$dir/ubuntu.img"
  echo "$IMAGE_SHA256  $dir/ubuntu.img" | sha256sum -c --quiet
  printf 'architecture: x86_64\ncreation_date: %s\nproperties:\n  description: %s\n' "$(date +%s)" "${IMAGE_URL##*/noble/}" >"$dir/metadata.yaml"
  tar -C "$dir" -cJf "$dir/metadata.tar.xz" metadata.yaml
  incus image import "$dir/metadata.tar.xz" "$dir/ubuntu.img" --alias "$IMAGE_ALIAS" --project "$PROJECT" </dev/null
  rm -r "$dir"
fi

step "Moving SSH to port $SSH_PORT, with keys only"
printf 'Port %s\nAuthenticationMethods publickey\nPasswordAuthentication no\n' "$SSH_PORT" >/etc/ssh/sshd_config.d/10-incus-host.conf
sshd -t
systemctl restart ssh

[ ! -d "$CLIENT_DIR" ] || echo "Copy the login for OpenTofu: scp -P $SSH_PORT -r root@<this host>:incus ."
vms=$(incus list --all-projects -f csv) # on its own, so that an error stops the script instead of rebooting the host
if [ -z "$vms" ]; then
  echo "Done. Rebooting in 3 seconds to start the updated kernel. Port 22 is then free for the bastion."
  systemd-run -q --on-active=3 systemctl reboot
fi
