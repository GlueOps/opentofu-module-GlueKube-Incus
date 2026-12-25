resource "autoglue_ssh_key" "ssh_key" {
  name    = "${var.cluster_name}-${var.name}"
  comment = "GlueKube ${var.role} SSH Key"
}

module "vm" {
  source   = "../vm"
  for_each = toset([for i in range(var.node_count) : tostring(i)])

  name          = "${var.role}-${var.name}-${each.key}"
  public_key    = autoglue_ssh_key.ssh_key.public_key
  vcpu          = var.vcpu
  ram_gb        = var.ram_gb
  disk_gb       = var.disk_gb
  private_ip    = var.private_ips[tonumber(each.key)]
  incus_project = var.incus_project
}

# AutoGlue pins each server's SSH host key, so a rebuilt VM has to register as a new server.
resource "terraform_data" "vm" {
  for_each = module.vm
  input    = each.value.replaced
}

resource "autoglue_server" "node" {
  for_each           = module.vm
  hostname           = "${var.role}-${var.name}-${each.key}"
  private_ip_address = each.value.private_ip
  public_ip_address  = each.value.private_ip
  role               = var.role
  ssh_key_id         = autoglue_ssh_key.ssh_key.id
  ssh_user           = "cluster"

  lifecycle {
    replace_triggered_by = [terraform_data.vm[each.key]]
  }
}

resource "autoglue_node_pool" "node_pool" {
  name = "${var.role}-${var.name}"
  role = var.role
}

resource "autoglue_node_pool_servers" "node_pool_servers" {
  node_pool_id = autoglue_node_pool.node_pool.id
  server_ids   = [for s in autoglue_server.node : s.id]
}


resource "autoglue_taint" "node_taints" {
  for_each = { for idx, taint in var.kubernetes_taints : idx => taint }

  key    = each.value.key
  value  = each.value.value
  effect = each.value.effect
}


resource "autoglue_label" "node_labels" {
  for_each = var.kubernetes_labels
  key      = each.key
  value    = each.value
}

resource "autoglue_annotation" "node_annotations" {
  for_each = var.kubernetes_annotations
  key      = each.key
  value    = each.value
}

resource "autoglue_node_pool_labels" "node_pool_labels" {
  count        = length(var.kubernetes_labels) > 0 ? 1 : 0
  node_pool_id = autoglue_node_pool.node_pool.id
  label_ids    = [for label in autoglue_label.node_labels : label.id]
}

resource "autoglue_node_pool_taints" "node_pool_taints" {
  count        = length(var.kubernetes_taints) > 0 ? 1 : 0
  node_pool_id = autoglue_node_pool.node_pool.id
  taint_ids    = [for taint in autoglue_taint.node_taints : taint.id]
}

resource "autoglue_node_pool_annotations" "node_pool_annotations" {
  count          = length(var.kubernetes_annotations) > 0 ? 1 : 0
  node_pool_id   = autoglue_node_pool.node_pool.id
  annotation_ids = [for annotation in autoglue_annotation.node_annotations : annotation.id]
}
