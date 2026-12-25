<!-- BEGIN_TF_DOCS -->
# opentofu-module-GlueKube-Incus

This OpenTofu module deploys a GlueKube Kubernetes cluster as VMs on a single [Incus](https://linuxcontainers.org/incus/) host with one public IP.

The VMs sit on a private network. Their outbound traffic is NATed behind the host's IP. The only way in is port 22, which Incus forwards to the bastion for AutoGlue. Use [GlueLB](https://github.com/GlueOps/gluelb) for web traffic: there are no load balancer nodes.

**One cluster per public IP.** AutoGlue always connects to the bastion on port 22, and only one bastion can have it.

**One host is one failure domain.** Losing it loses the cluster, and GlueKube has no etcd restore. Three masters survive losing a VM, not losing the host.

## Prepare the host

Needs a dedicated machine with Debian 13, an SSH key for root, and virtualization enabled in the BIOS. Use SSDs: every etcd write waits for the disk. Don't install Docker on it, because its firewall rules block the VMs' traffic.

1. Install Debian 13. On a Hetzner dedicated server, use [`scripts/hetzner-installimage.conf`](scripts/hetzner-installimage.conf).
2. Allow ports 22, 2222 and 8443 in the provider's firewall. The script moves the host's SSH to 2222, and without that port you are locked out.
3. Copy [`scripts/setup-incus-host.sh`](scripts/setup-incus-host.sh) to the host and run it. It updates Debian, installs and configures Incus, creates the certificates, and reboots:
   ```sh
   scp scripts/setup-incus-host.sh root@203.0.113.10:
   ssh root@203.0.113.10 bash setup-incus-host.sh
   ```
   The VM disks go to `/var/lib/gluekube-vm-disks`. To use another folder, for example one on a second disk (not its mount point, which holds `lost+found`), or another network, change the settings at the top of the script first. Later changes need a reset.
4. Once the host is back, copy the folder OpenTofu logs in with, then delete it on the host:
   ```sh
   scp -P 2222 -r root@203.0.113.10:incus .
   ssh -p 2222 root@203.0.113.10 rm -r incus
   ```

Keep the `incus` folder in the private captain repository, in `terraform/gluekube`. Its key can create, read and delete this cluster's VMs. It can't log in to the host or reach other projects, but it can redirect the host's ports to a VM, SSH and the API included. The API listens on port 8443 on every address: allow only the addresses you need in the provider's firewall.

## Use it

Set the cluster's `provider_credentials` in the tenant repository. Without it, the captain repository gets an empty `terraform/gluekube/.tfvars`:

```hcl
provider_credentials = {
  name       = "incus"
  endpoint   = "https://203.0.113.10:8443"
  config_dir = "./incus" # the folder copied from the host, relative to terraform/gluekube
}
```

Then, in the captain repository's `terraform/gluekube/main.tf`:

```hcl
module "captain" {
  source                = "git::https://github.com/GlueOps/opentofu-module-GlueKube-Incus.git?ref=v0.0.0" # x-release-please-version
  gluekube_docker_image = "ghcr.io/glueops/gluekube"
  gluekube_docker_tag   = "v1.35.9-gluekube.5"

  provider_credentials = var.provider_credentials # from terraform/gluekube/.tfvars

  incus_config = {
    public_ip_address = "203.0.113.10"
  }

  cluster_metadata = {
    calico_network_calico_cidr = var.calico_config.calico_network_calico_cidr # from terraform/gluekube/.tfvars
    network_service_cidr       = "192.168.0.0/16"
  }

  autoglue = {
    autoglue_cluster_name = var.autoglue_cluster_name

    credentials = {
      autoglue_key        = var.autoglue_key
      autoglue_org_secret = var.autoglue_org_secret
      base_url            = var.autoglue_base_url
    }

    route_53_config = {
      aws_region    = var.route53_region
      domain_name   = var.domain_name
      zone_id       = var.route53_zone_id
      credential_id = var.autoglue_credentials_id
    }
  }

  node_pools = [
    {
      name       = "control-1"
      role       = "master"
      node_count = 3
      vcpu       = 4
      ram_gb     = 6
      disk_gb    = 30
      ip_offset  = 20 # 10.10.0.20 to .22
    },
    {
      name       = "platform-1"
      role       = "worker"
      node_count = 3
      vcpu       = 4
      ram_gb     = 8
      disk_gb    = 30
      ip_offset  = 30
      kubernetes_labels = {
        "glueops.dev/role" = "glueops-platform"
      }
      kubernetes_taints = [{
        key    = "glueops.dev/role"
        value  = "glueops-platform"
        effect = "NoSchedule"
      }]
    },
    {
      name       = "clusterwide-1"
      role       = "worker"
      node_count = 2
      vcpu       = 4
      ram_gb     = 6
      disk_gb    = 30
      ip_offset  = 40
    },
  ]
}
```

Run `tofu apply`. It takes at least 10 minutes whenever it creates VMs, because it waits for them to install updates and reboot. Then wait until AutoGlue shows the bastion as `ready`, then run the **Setup** action in AutoGlue. A new cluster always starts with Setup; use **Sync** only after it has succeeded.

VMs get their address over DHCP, and each one's is reserved. Every pool, old or new, needs its own range of addresses between `.2` and `.199`; the bastion has `.10`.

### Size the host

- **Memory:** the `ram_gb` of all VMs plus the largest pool again must fit, with about 4 GB left for the host. The example above, which runs the whole GlueOps platform, uses 56 GB, and 74 GB while its masters rotate. The setup script limits the project to what the host had when it ran, so an apply that needs more fails with `Reached maximum aggregate value`. After adding memory, raise it with `incus project set <project> limits.memory=<n>GiB`.
- **Small host, and always for the platform nodes:** split a worker pool into several pools of one node each. Then a rotation only needs room for one more node, and Vault never loses more than one copy. Keep all masters in one pool: rotate-master-nodes replaces every master in the cluster, whichever pool it is in.
- **Minimum for the platform:** 6 GB per master and 8 GB per platform node. With 4 and 6 GB, Kubernetes evicted pods in a loop.
- **Disk:** the same goes for `disk_gb`. The project has a limit for it too (`limits.disk`). `incus project info gluekube` on the host shows how much is left for a rotation.

## Rotate a node pool

Rotate a pool to change its image, size, addresses or names, or to replace a broken node that has already joined and still answers over SSH. Both pools run at the same time, so the host needs free memory and disk for a second copy. Rotate one pool at a time.

**A node that no longer answers blocks every AutoGlue action**, a rotation included, while its pool is attached: [replace it](#replace-a-dead-node) first.

After an apply that created VMs, give them a few more minutes before you run an action. An action that logs in just before a VM reboots can hang.

**Every plan must match the "Plan shows" column. Stop if it doesn't.**

### Workers

**Don't rotate the pool that runs the GlueOps platform (`platform-1` above) this way.** All copies of Vault keep their data on its nodes, and deleting those nodes loses every secret. It is not tested, and we expect Sync to hang: Vault allows only one copy to be down, and that copy can't start again without its volume. Use platform pools of one node each instead, rotate one at a time, and wait until all Vault pods are `Ready` and have rejoined before the next. Have a Vault backup first.

| | Change | Plan shows | Then |
|---|---|---|---|
| 1 | Add the new pool (new `name` and `ip_offset`) and set `attached = false` on the old one | New pool created, **0 to destroy** | Run **Sync**: it joins the new nodes and drains the old ones |
| 2 | | | Check that the new nodes are `Ready`, which can take a minute after the Sync, and the old ones are gone from `kubectl get nodes` |
| 3 | Delete the old pool | Only the old pool destroyed | |

Volumes from `local-path` live on their node and are lost with it. A pod that used one stays `Pending` until you delete its claim, the pod, and the volume left behind:

```sh
kubectl get pv -o custom-columns='PV:.metadata.name,NAMESPACE:.spec.claimRef.namespace,CLAIM:.spec.claimRef.name,NODE:.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]'
kubectl -n <namespace> delete pvc <claim> --wait=false
kubectl -n <namespace> delete pod <pod>
kubectl delete pv <pv>
```

**When the host has no room for both pools**, a worker pool without Vault can leave first. Its pods have nowhere to run until the new nodes are there, about 20 minutes:

| | Change | Plan shows | Then |
|---|---|---|---|
| 1 | Set `attached = false` on the old pool | **0 to destroy** | Run **Sync**. It must succeed, and the old nodes must be gone from `kubectl get nodes` |
| 2 | Replace the old pool with the new one (new `name` and `ip_offset`) | Only the old pool destroyed, new pool created | Run **Sync** |

Creating VMs keeps the host's disk busy: the Kubernetes API can fail for up to about half a minute.

### Masters

| | Change | Plan shows | Then |
|---|---|---|---|
| 1 | Add the new pool. **Leave the old one attached**: AutoGlue runs the rotation from it | New pool created, **0 to destroy** | Run **rotate-master-nodes**, once |
| 2 | | | Check that only the new masters are in `kubectl get nodes` |
| 3 | Set `attached = false` on the old pool | **0 to destroy** | Don't run rotate-master-nodes again: it would rotate back |
| 4 | Delete the old pool | Only the old pool destroyed | |

Expect one or two interruptions of up to a minute: workers that were connected to a removed master need that long to switch over.

**If rotate-master-nodes fails**, look at `kubectl get nodes` before you do anything:

- No old master is gone yet: run it again.
- An old master is gone and a new one is `Ready`: don't run it again, because it would add the old one back. Set `attached = false` on the old pool, apply, and run **Sync**. Not tested yet.

**If the new pool has another number of masters**, the rotation still ends with the wrong number, because it adds only as many as it removes. Run **Sync** between steps 3 and 4: it adds the missing masters and removes the leftover old ones. Check that `kubectl get nodes` shows exactly the new pool's masters before step 4. Not tested yet.

## Scale a pool

- **Add workers:** raise `node_count`, apply (the plan must show **0 to destroy**), then run **Sync**.
- **Remove workers, or change the number of masters:** rotate to a pool of the new size (for masters, with the extra Sync described above). Never lower `node_count`: it deletes the VMs before anything drains them, and with masters that can destroy etcd.

## Replace a dead node

For a node that joined the cluster and is lost for good. Tested with one worker and one master (not the first one).
About 20 minutes per node, 10 of them waiting for the first boot. Replace one node at a time.

Until it is replaced, every AutoGlue action waits 20 minutes for the dead node and then fails. The cluster itself keeps running.

Below, `<node>` is for example `worker-clusterwide-1-1`: pool `clusterwide-1`, number `1`.

1. On the host, make sure the old VM is off and stays off:
   ```sh
   incus stop --force --project gluekube <node>
   ```
2. **Masters only.** The other two masters must be healthy. If they aren't, stop here: removing a member could cost you etcd.
   Log in to a healthy master and back up etcd first. The file contains the cluster's secrets:
   ```sh
   sudo ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key snapshot save /root/etcd-backup.db
   ```
   Then check that both healthy masters answer:
   ```sh
   E="kubectl -n kube-system exec etcd-<healthy master> -- etcdctl --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key"
   $E member list                                            # the dead master's id is in the first column
   $E endpoint health --endpoints=https://<ip of healthy master 1>:2379,https://<ip of healthy master 2>:2379   # both must be healthy
   ```
   Only if they do, remove the dead one:
   ```sh
   $E member remove <id of the dead master>
   $E endpoint health --cluster                              # 2 healthy members
   ```
   Until step 5 is done, losing another master stops the cluster.
3. Delete the node. Do this soon: its pods only move once Kubernetes gives up on it, which takes about 5 minutes otherwise.
   ```sh
   kubectl delete node <node>
   ```
4. Build the VM again. The plan must show **3 to add, 2 to change, 3 to destroy**, all for this one node and its pool's server list:
   ```sh
   tofu apply -replace='module.captain.module.node_pool["<pool>"].module.vm["<number>"].incus_instance.vm'
   ```
   It ends with a `server_not_found` error from AutoGlue after about 10 minutes. That is expected. Run `tofu apply` again: it must show no changes.
5. Run **Sync** in AutoGlue (6 to 7 minutes). Then wait until `kubectl get nodes` shows the node as `Ready`: Sync can finish before that.
   The node has the same name, address, labels and taints as before. For a master, also check that `$E endpoint health --cluster` shows 3 healthy members.
6. **Workers with `local-path` volumes.** The data is gone, but the volumes still point to a node with this name, so pods start again with **empty** volumes
   and without any error. For a clean volume, list the volumes and delete the claim and its pod with the [commands above](#workers). Leave out `delete pv`.

Not tested: losing the first master, a platform node (Vault, Loki and Prometheus volumes) or two nodes at once, and restoring the etcd backup.

## Other operations

- **Upgrade Kubernetes:** change `gluekube_docker_tag`, apply, then run **upgrade-cluster**. Not tested on Incus yet.
- **Replace a node that never joined:** `tofu apply -replace='module.captain.module.node_pool["<pool>"].module.vm["<n>"].incus_instance.vm'`. The first apply ends with a `server_not_found` error from AutoGlue; apply again, then run **Sync**.
- **Replace a node that has joined:** if it still answers over SSH, rotate its pool. If not, [replace it](#replace-a-dead-node).
- **Replace the bastion:** `tofu apply -replace=module.captain.module.bastion.incus_instance.vm`. It registers with AutoGlue as a new server. The cluster keeps running meanwhile.
- **Change `vcpu`, `ram_gb`, `disk_gb`, `ip_offset`, labels, taints or annotations:** rotate the pool. Don't change them on an existing pool: Sync doesn't look at labels, taints or annotations unless a node is added or removed.
- **Replace the client certificate** (it leaked, or its 10 years are over): on the host, run `incus config trust list`, `incus config trust remove <fingerprint>`, `rm -rf /root/incus` and `bash setup-incus-host.sh`, then copy the `incus` folder again. The VMs keep running.
- **Update the host:** `apt update && apt upgrade` on the host. If that updated the kernel or QEMU, reboot the host too: running VMs keep using the old versions until then. Nothing installs Incus fixes for you, so do this regularly while its API is public. Incus comes from Debian's backports and stays on 7.0, its long-term support series. If `apt policy incus` lists something newer than 7.0, Debian may have stopped fixing 7.0: plan an upgrade.
- **Start over on the same host:** run `tofu destroy`, then `bash setup-incus-host.sh --reset-delete-everything` on the host. It deletes every VM and disk without asking, sets Incus up again and creates a new `incus` folder to copy. There is no undo.
- **Reboot the host:** `systemctl reboot`. The VMs start again by themselves with the same addresses. On our test host all nodes were `Ready` after 3 minutes and the sites answered after 4. If a site then answers some requests with 404, a Traefik pod started without its plugin: restart the Traefik pods.

New Ubuntu images and cloud-init changes only reach new VMs, so a module upgrade never replaces a node.

The host keeps the Ubuntu image from the day it was set up, and new VMs install updates on their first boot. For a newer image, change `IMAGE_URL` and `IMAGE_SHA256` at the top of the script, run `incus image delete ubuntu-24.04 --project gluekube` on the host, then `bash setup-incus-host.sh` again.

## Troubleshoot

Log in to nodes through the bastion with `gluekube-ssh ssh <cluster> --node <node>`. `incus exec` doesn't work: the VMs run Ubuntu's own cloud image, which has no Incus agent.

| Problem | Look at |
|---|---|
| AutoGlue can't reach the bastion | Port 22 in the provider's firewall; `incus list --project gluekube` |
| A VM doesn't start | `incus info <vm> --show-log --project gluekube`; free memory, and `df -h` for a full disk |
| SSH to a node fails | On the host: `incus console <vm> --project gluekube --show-log` |
| Setup or Sync reports a failed first boot | On the node: `/var/lib/cloud/instance/first-boot.json` and `/var/log/cloud-init-output.log` |

## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_autoglue"></a> [autoglue](#requirement\_autoglue) | 0.10.12 |
| <a name="requirement_incus"></a> [incus](#requirement\_incus) | 1.2.1 |
| <a name="requirement_time"></a> [time](#requirement\_time) | 0.14.2 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_autoglue"></a> [autoglue](#provider\_autoglue) | 0.10.12 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

| Name | Source | Version |
|------|--------|---------|
| <a name="module_bastion"></a> [bastion](#module\_bastion) | ./modules/vm | n/a |
| <a name="module_cluster_metadata"></a> [cluster\_metadata](#module\_cluster\_metadata) | git::https://github.com/GlueOps/opentofu-module-autoglue-metadata.git | bd553b191da5981281a57673daff5c2bb3fc7997 |
| <a name="module_node_pool"></a> [node\_pool](#module\_node\_pool) | ./modules/gluekube | n/a |

## Resources

| Name | Type |
|------|------|
| autoglue_cluster.cluster | resource |
| autoglue_cluster_bastion.bastion | resource |
| autoglue_cluster_captain_domain.domain | resource |
| autoglue_cluster_control_plane_record_set.ctrl_record | resource |
| autoglue_cluster_node_pools.autoglue_cluster_node_pools | resource |
| autoglue_domain.captain | resource |
| autoglue_record_set.cluster_record | resource |
| autoglue_server.bastion | resource |
| autoglue_ssh_key.bastion | resource |
| [terraform_data.bastion](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_autoglue"></a> [autoglue](#input\_autoglue) | Configuration for the AutoGlue platform integration, including cluster naming, credentials, and Route53 DNS settings. | <pre>object({<br/>    autoglue_cluster_name = string<br/><br/>    credentials = object({<br/>      autoglue_key        = string<br/>      autoglue_org_secret = string<br/>      base_url            = string<br/>    })<br/><br/>    route_53_config = object({<br/>      aws_region    = string<br/>      domain_name   = string<br/>      zone_id       = string<br/>      credential_id = string<br/>    })<br/>  })</pre> | n/a | yes |
| <a name="input_bastion"></a> [bastion](#input\_bastion) | Bastion VM. ip\_offset is its place in the Incus network: 10 is 10.10.0.10. ip\_offset and disk\_gb only apply when the VM is created. | <pre>object({<br/>    vcpu      = optional(number, 2)<br/>    ram_gb    = optional(number, 2)<br/>    disk_gb   = optional(number, 30)<br/>    ip_offset = optional(number, 10)<br/>  })</pre> | `{}` | no |
| <a name="input_cluster_metadata"></a> [cluster\_metadata](#input\_cluster\_metadata) | Structured cluster metadata passed through to the autoglue-metadata module:<br/>  - calico\_network\_calico\_cidr: CIDR block for the Calico pod network (e.g. "172.16.0.0/16").<br/>  - network\_service\_cidr:       CIDR block for Kubernetes services (e.g. "192.168.0.0/16").<br/>Neither may overlap the Incus network (10.10.0.0/24). | <pre>object({<br/>    calico_network_calico_cidr = string<br/>    network_service_cidr       = string<br/>    cloud_vars                 = optional(map(string), {})<br/>  })</pre> | n/a | yes |
| <a name="input_gluekube_docker_image"></a> [gluekube\_docker\_image](#input\_gluekube\_docker\_image) | n/a | `string` | `"ghcr.io/glueops/gluekube"` | no |
| <a name="input_gluekube_docker_tag"></a> [gluekube\_docker\_tag](#input\_gluekube\_docker\_tag) | n/a | `string` | `"v1.35.9-gluekube.5"` | no |
| <a name="input_incus_config"></a> [incus\_config](#input\_incus\_config) | The Incus host. scripts/setup-incus-host.sh sets it up: project and network\_cidr must match the settings at its top. | <pre>object({<br/>    public_ip_address = string<br/>    project           = optional(string, "gluekube")<br/>    # Must match the network's own setting: Incus doesn't show it to the restricted certificate.<br/>    network_cidr = optional(string, "10.10.0.0/24")<br/>  })</pre> | n/a | yes |
| <a name="input_node_pools"></a> [node\_pools](#input\_node\_pools) | Node pools. Each node is one VM on the private network.<br/>  - ip\_offset: address of the pool's first node; the others follow. 20 with 3 nodes is 10.10.0.20 to .22.<br/>               A replacement pool needs its own range, because both pools run during a rotation.<br/>  - attached:  false takes the pool out of the cluster on the next AutoGlue action and keeps its VMs. See "Rotate a node pool" in the README.<br/>ip\_offset and disk\_gb only apply when a VM is created: to change them, rotate the pool. | <pre>list(object({<br/>    name                   = string<br/>    role                   = string<br/>    node_count             = number<br/>    vcpu                   = number<br/>    ram_gb                 = number<br/>    disk_gb                = number<br/>    ip_offset              = number<br/>    kubernetes_labels      = optional(map(string), {})<br/>    kubernetes_annotations = optional(map(string), {})<br/>    kubernetes_taints = optional(list(object({<br/>      key    = string<br/>      value  = string<br/>      effect = string<br/>    })), [])<br/>    attached = optional(bool, true)<br/>  }))</pre> | n/a | yes |
| <a name="input_provider_credentials"></a> [provider\_credentials](#input\_provider\_credentials) | How OpenTofu reaches the Incus host:<br/>  - name:       label for the cluster's provider in AutoGlue, e.g. "incus".<br/>  - endpoint:   Incus API, e.g. "https://203.0.113.10:8443".<br/>  - config\_dir: folder with client.crt, client.key and servercerts/host.crt. | <pre>object({<br/>    name       = string<br/>    endpoint   = string<br/>    config_dir = string<br/>  })</pre> | n/a | yes |

## Outputs

No outputs.
<!-- END_TF_DOCS -->