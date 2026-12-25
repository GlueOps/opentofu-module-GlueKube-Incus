# opentofu-module-GlueKube-Incus

OpenTofu module that builds a GlueKube (kubeadm) cluster as VMs on one Incus host with one public IP. Sibling of the
GlueKube Proxmox, AWS and HetznerCloud modules: keep inputs and AutoGlue resources in line with them.

## Map

- `*.tf`: bastion, node pools, AutoGlue cluster, DNS. `variables.tf` holds all validation.
- `modules/vm`: one Incus VM, used for nodes and the bastion. `modules/gluekube`: one node pool.
- `scripts/`: host setup. `setup-incus-host.sh` installs Incus, holds its whole configuration, and creates the client certificate.
- `docs/.header.md`: the README's text. `README.md` is generated from it by terraform-docs; edit the header.
- `examples/test`: root module for a real test cluster. `tests/`: unit tests with mocked providers.

## Build and test (in Docker)

```sh
docker run --rm -v "$PWD":/w -w /w ghcr.io/opentofu/opentofu:1.12.5 fmt -check -recursive
docker run --rm -v "$PWD":/w -w /w ghcr.io/opentofu/opentofu:1.12.5 init -backend=false
docker run --rm -v "$PWD":/w -w /w ghcr.io/opentofu/opentofu:1.12.5 test
docker run --rm -v "$PWD":/w -w /w koalaman/shellcheck:v0.11.0 scripts/setup-incus-host.sh
```

Mocks can't show that VMs boot or join. After changing `modules/vm` or `scripts/`, build a real cluster and rotate a
worker and a master pool with the README's steps. The rotation plans must show 0 to destroy where the README says so.

## Rules

- A module change must never replace or re-register running VMs: check with a plan against an existing cluster.
- Provider versions are pinned exactly; `scripts/lock.sh` regenerates `examples/test/.terraform.lock.hcl`.
- Never commit an Incus client key, tfvars or state.

## Decisions

- One host, one public IP, one cluster per IP. No public pools and no load balancer nodes: web traffic uses GlueLB.
- The host's sshd is on 2222, because AutoGlue only connects to bastions on port 22.
- The client certificate is limited to one VM-only project. It can't read network settings, so `network_cidr` is an input,
  and can't set low-level options such as `boot.host_shutdown_timeout`.
- The Incus API listens publicly for now. A firewall allow-list comes later.
- The client key lives in the private captain repository.
- Ubuntu's own cloud image, imported by the setup script. The one on `images:` lacks sshd, dig and other packages.
- A fixed 10-minute `time_sleep` per new VM: the image has no Incus agent, and the provider's `wait_for` gives up after 3
  minutes. Revisit once a provider release has the `timeouts` block (lxc/terraform-provider-incus#502).
- The hypervisor uses public Debian mirrors, the VMs repo.gpkg.io.
- Only Incus comes from Debian backports, for 7.0 (LTS), pinned to 7.0.x and updated by hand. Debian 13's own 6.0 had about 55 known
  CVEs open in December 2026 that 7.0 had fixed. Not Zabbly: its 7.0.2 build of 2026-12-19 left VMs off after they rebooted
  (lxc/incus#4698), and it keeps only two builds to go back to.
- VM disks are files in a folder on the host, not LVM: no partitions to plan or wipe, and one disk is enough. Accepted cost,
  measured: creating 3 VMs takes 3 minutes instead of 21 seconds, and raises etcd-style write latency (p99) to 114 ms instead of 30 ms.
- The setup script runs once and moves SSH straight to 2222. A blocked port 2222 locks you out, which is accepted on a fresh host.
- Node changes, sizes included, are always node pool replacements. The exception is a dead node, which is rebuilt in place (README). Resizing existing VMs is not supported or tested.
- No `boot.autorestart`: it restarts a VM while tofu is deleting it, and the delete never finishes.
- `upgrade-cluster` is not tested on Incus yet.
