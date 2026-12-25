terraform {
  required_version = ">= 1.9" # node_pools' validation reads var.bastion

  required_providers {
    incus = {
      source  = "lxc/incus"
      version = "1.2.1"
    }
    time = {
      source  = "hashicorp/time"
      version = "0.14.2"
    }
    autoglue = {
      source  = "registry.terraform.io/GlueOps/autoglue"
      version = "0.10.12"
    }
  }
}

provider "incus" {
  # Holds client.crt, client.key and servercerts/host.crt. The provider takes no inline certificates.
  config_dir     = var.provider_credentials.config_dir
  default_remote = "host"

  remote {
    name    = "host"
    address = var.provider_credentials.endpoint
  }
}

provider "autoglue" {
  base_url   = var.autoglue.credentials.base_url
  org_key    = var.autoglue.credentials.autoglue_key
  org_secret = var.autoglue.credentials.autoglue_org_secret
}
