resource "autoglue_ssh_key" "bastion" {
  name    = "${var.autoglue.autoglue_cluster_name}-bastion"
  comment = "GlueKube bastion SSH Key"
}

module "bastion" {
  source = "./modules/vm"

  name          = "bastion"
  public_key    = autoglue_ssh_key.bastion.public_key
  vcpu          = var.bastion.vcpu
  ram_gb        = var.bastion.ram_gb
  disk_gb       = var.bastion.disk_gb
  private_ip    = cidrhost(var.incus_config.network_cidr, var.bastion.ip_offset)
  forward_ssh   = true
  incus_project = var.incus_config.project
}

# AutoGlue pins each server's SSH host key, so a rebuilt bastion has to register as a new server.
resource "terraform_data" "bastion" {
  input = module.bastion.replaced
}

resource "autoglue_server" "bastion" {
  hostname           = "bastion"
  private_ip_address = module.bastion.private_ip
  public_ip_address  = var.incus_config.public_ip_address
  role               = "bastion"
  ssh_key_id         = autoglue_ssh_key.bastion.id
  ssh_user           = "cluster"

  lifecycle {
    replace_triggered_by = [terraform_data.bastion]
  }
}

resource "autoglue_cluster_bastion" "bastion" {
  cluster_id = autoglue_cluster.cluster.id
  server_id  = autoglue_server.bastion.id

  # Detach first: AutoGlue can't delete a server that is still attached.
  lifecycle {
    replace_triggered_by = [autoglue_server.bastion]
  }
}
