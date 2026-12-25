module "node_pool" {
  for_each               = { for np in var.node_pools : np.name => np }
  source                 = "./modules/gluekube"
  name                   = each.value.name
  role                   = each.value.role
  node_count             = each.value.node_count
  vcpu                   = each.value.vcpu
  ram_gb                 = each.value.ram_gb
  disk_gb                = each.value.disk_gb
  private_ips            = [for i in range(each.value.node_count) : cidrhost(var.incus_config.network_cidr, each.value.ip_offset + i)]
  kubernetes_labels      = each.value.kubernetes_labels
  kubernetes_taints      = each.value.kubernetes_taints
  kubernetes_annotations = each.value.kubernetes_annotations
  cluster_name           = var.autoglue.autoglue_cluster_name
  attached               = each.value.attached
  incus_project          = var.incus_config.project
}

locals {
  attached_pools = [for np in module.node_pool : np if np.attached]
}

resource "autoglue_cluster_node_pools" "autoglue_cluster_node_pools" {
  cluster_id    = autoglue_cluster.cluster.id
  node_pool_ids = local.attached_pools[*].node_pool_id
}
