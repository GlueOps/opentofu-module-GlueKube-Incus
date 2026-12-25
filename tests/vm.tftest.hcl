# The VM module on its own: what may never change on a running VM.

mock_provider "incus" {}

mock_provider "time" {}

variables {
  name          = "bastion"
  public_key    = "ssh-ed25519 old"
  vcpu          = 2
  ram_gb        = 2
  disk_gb       = 30
  private_ip    = "10.10.0.10"
  forward_ssh   = true
  incus_project = "gluekube"
}

run "creates_the_vm" {
  module {
    source = "./modules/vm"
  }
  assert {
    condition     = one([for d in incus_instance.vm.device : d.properties if d.type == "proxy"]) == tomap({ nat = "true", listen = "tcp:0.0.0.0:22", connect = "tcp:10.10.0.10:22" })
    error_message = "the host's port 22 must be forwarded to the bastion"
  }
}

run "changed_cloud_config_leaves_a_running_vm_alone" {
  variables {
    public_key = "ssh-ed25519 new"
  }
  module {
    source = "./modules/vm"
  }
  assert {
    condition     = strcontains(incus_instance.vm.config["cloud-init.user-data"], "ssh-ed25519 old") && strcontains(module.cloud_init.user_data, "ssh-ed25519 new")
    error_message = "a new cloud-config must not reach a running VM"
  }
}
