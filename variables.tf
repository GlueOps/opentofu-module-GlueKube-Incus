variable "provider_credentials" {
  description = <<-EOT
    How OpenTofu reaches the Incus host:
      - name:       label for the cluster's provider in AutoGlue, e.g. "incus".
      - endpoint:   Incus API, e.g. "https://203.0.113.10:8443".
      - config_dir: folder with client.crt, client.key and servercerts/host.crt.
  EOT
  type = object({
    name       = string
    endpoint   = string
    config_dir = string
  })

  validation {
    condition = alltrue([
      for f in ["client.crt", "client.key", "servercerts/host.crt"] : fileexists("${var.provider_credentials.config_dir}/${f}")
    ])
    error_message = "provider_credentials.config_dir must contain client.crt, client.key and servercerts/host.crt. See \"Prepare the host\" in the README."
  }
}

variable "incus_config" {
  description = "The Incus host. scripts/setup-incus-host.sh sets it up: project and network_cidr must match the settings at its top."
  type = object({
    public_ip_address = string
    project           = optional(string, "gluekube")
    # Must match the network's own setting: Incus doesn't show it to the restricted certificate.
    network_cidr = optional(string, "10.10.0.0/24")
  })

  validation {
    condition     = can(cidrhost("${var.incus_config.public_ip_address}/32", 0))
    error_message = "incus_config.public_ip_address must be the host's public IPv4 address. AutoGlue connects to the bastion there, on port 22."
  }

  validation {
    condition     = can(regex("/24$", var.incus_config.network_cidr)) && can(cidrhost(var.incus_config.network_cidr, 0))
    error_message = "incus_config.network_cidr must be an IPv4 /24, for example 10.10.0.0/24."
  }
}

variable "gluekube_docker_image" {
  type    = string
  default = "ghcr.io/glueops/gluekube"
}

variable "gluekube_docker_tag" {
  type    = string
  default = "v1.35.9-gluekube.5"
}

variable "bastion" {
  description = "Bastion VM. ip_offset is its place in the Incus network: 10 is 10.10.0.10. ip_offset and disk_gb only apply when the VM is created."
  type = object({
    vcpu      = optional(number, 2)
    ram_gb    = optional(number, 2)
    disk_gb   = optional(number, 30)
    ip_offset = optional(number, 10)
  })
  default = {}
}

variable "autoglue" {
  description = "Configuration for the AutoGlue platform integration, including cluster naming, credentials, and Route53 DNS settings."
  type = object({
    autoglue_cluster_name = string

    credentials = object({
      autoglue_key        = string
      autoglue_org_secret = string
      base_url            = string
    })

    route_53_config = object({
      aws_region    = string
      domain_name   = string
      zone_id       = string
      credential_id = string
    })
  })
}

variable "node_pools" {
  description = <<-EOT
    Node pools. Each node is one VM on the private network.
      - ip_offset: address of the pool's first node; the others follow. 20 with 3 nodes is 10.10.0.20 to .22.
                   A replacement pool needs its own range, because both pools run during a rotation.
      - attached:  false takes the pool out of the cluster on the next AutoGlue action and keeps its VMs. See "Rotate a node pool" in the README.
    ip_offset and disk_gb only apply when a VM is created: to change them, rotate the pool.
  EOT
  type = list(object({
    name                   = string
    role                   = string
    node_count             = number
    vcpu                   = number
    ram_gb                 = number
    disk_gb                = number
    ip_offset              = number
    kubernetes_labels      = optional(map(string), {})
    kubernetes_annotations = optional(map(string), {})
    kubernetes_taints = optional(list(object({
      key    = string
      value  = string
      effect = string
    })), [])
    attached = optional(bool, true)
  }))

  validation {
    condition     = length([for np in var.node_pools : np if np.role == "master" && np.attached]) > 0
    error_message = "At least one node pool must have role = \"master\" and attached = true. In a master rotation, detach the old pool only when the new one has joined."
  }

  validation {
    condition     = alltrue([for np in var.node_pools : contains(["master", "worker"], np.role)])
    error_message = "Each node pool role must be either \"master\" or \"worker\"."
  }

  validation {
    condition     = length(distinct([for np in var.node_pools : np.name])) == length(var.node_pools)
    error_message = "Node pool names must be unique. To rotate a pool, add a new one under a new name."
  }

  validation {
    # "<role>-<name>-<index>" is the VM, host and Kubernetes node name: at most 63 characters.
    condition     = alltrue([for np in var.node_pools : can(regex("^[a-z0-9]([a-z0-9-]{0,48}[a-z0-9])?$", np.name))])
    error_message = "Node pool names may only use lowercase letters, digits and '-', must start and end with a letter or digit, and be at most 50 characters."
  }

  validation {
    # GlueKube refuses an even control plane. Each pool on its own, because old and new masters overlap in a rotation.
    condition     = alltrue([for np in var.node_pools : np.role != "master" || np.node_count % 2 == 1])
    error_message = "Master pools need an odd node_count (1, 3 or 5)."
  }

  validation {
    condition = alltrue([
      for r in concat([[var.bastion.ip_offset, 1]], [for np in var.node_pools : [np.ip_offset, np.node_count]]) :
      r[0] >= 2 && r[0] + r[1] <= 200
    ])
    error_message = "ip_offset must keep every node between .2 and .199: .1 is the gateway and .200 onwards is the DHCP range."
  }

  validation {
    # Building the map fails on a duplicate address.
    condition = can({
      for ip in flatten([var.bastion.ip_offset, [for np in var.node_pools : range(np.ip_offset, np.ip_offset + np.node_count)]]) : ip => true
    })
    error_message = "Node addresses overlap: each pool uses node_count addresses from its ip_offset on, and the bastion uses one at bastion.ip_offset (default 10)."
  }
}

variable "cluster_metadata" {
  type = object({
    calico_network_calico_cidr = string
    network_service_cidr       = string
    cloud_vars                 = optional(map(string), {})
  })
  description = <<-EOT
    Structured cluster metadata passed through to the autoglue-metadata module:
      - calico_network_calico_cidr: CIDR block for the Calico pod network (e.g. "172.16.0.0/16").
      - network_service_cidr:       CIDR block for Kubernetes services (e.g. "192.168.0.0/16").
    Neither may overlap the Incus network (10.10.0.0/24).
  EOT
}
