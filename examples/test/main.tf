module "captain" {
  source = "../../"

  provider_credentials = var.provider_credentials
  incus_config         = var.incus_config

  cluster_metadata = {
    calico_network_calico_cidr = "172.16.0.0/16"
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
      credential_id = var.autoglue_credential_id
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
      ip_offset  = 20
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
