# One VM with a reserved address, booted with GlueKube's shared cloud-config. Nodes and the bastion both use it.
module "cloud_init" {
  source = "git::https://github.com/GlueOps/opentofu-module-GlueKube-cloudinit.git?ref=v0.2.0"

  hostname   = var.name
  public_key = var.public_key
}

resource "incus_instance" "vm" {
  name     = var.name
  project  = var.incus_project
  type     = "virtual-machine"
  image    = "ubuntu-24.04" # imported by scripts/setup-incus-host.sh
  profiles = []

  config = {
    "boot.autostart"       = "true"
    "limits.cpu"           = tostring(var.vcpu)
    "limits.memory"        = "${var.ram_gb}GiB"
    "cloud-init.user-data" = module.cloud_init.user_data
  }

  device {
    name = "eth0"
    type = "nic"
    properties = {
      network        = "gluekube0" # created by scripts/setup-incus-host.sh, like the storage pool
      "ipv4.address" = var.private_ip
    }
  }

  device {
    name = "root"
    type = "disk"
    properties = {
      path = "/"
      pool = "vms"
      size = "${var.disk_gb}GiB"
    }
  }

  # Ubuntu's image has no Incus agent to fetch the cloud-config, so it gets it as a disk.
  device {
    name = "cloud-init"
    type = "disk"
    properties = {
      source = "cloud-init:config"
    }
  }

  dynamic "device" {
    for_each = var.forward_ssh ? [1] : []
    content {
      name = "ssh"
      type = "proxy"
      properties = {
        nat     = "true"
        listen  = "tcp:0.0.0.0:22"
        connect = "tcp:${var.private_ip}:22"
      }
    }
  }

  # A newer image, a changed cloud-config or another ip_offset or disk size must never touch a running VM.
  lifecycle {
    ignore_changes = [image, device, config["cloud-init.user-data"]]
  }
}

# A new VM installs updates and reboots by itself. AutoGlue must not log in before that: a connection cut by the
# reboot can hang its run. Ubuntu's image has no agent to ask, so this waits long enough instead.
resource "time_sleep" "first_boot" {
  create_duration = "10m"
  # `architecture` is the one computed attribute that is only unknown when the VM is created anew.
  triggers = { vm = incus_instance.vm.architecture }
}
