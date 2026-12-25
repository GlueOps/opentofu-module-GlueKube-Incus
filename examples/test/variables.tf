variable "provider_credentials" {
  type = object({
    name       = string
    endpoint   = string
    config_dir = string
  })
}

variable "incus_config" {
  type = object({
    public_ip_address = string
    project           = optional(string, "gluekube")
    network_cidr      = optional(string, "10.10.0.0/24")
  })
}


################################
# AutoGlue integration
################################
variable "autoglue_cluster_name" {
  type        = string
  description = "Cluster name to register in AutoGlue."
}

variable "autoglue_key" {
  type        = string
  description = "AutoGlue org key."
  sensitive   = true
}

variable "autoglue_org_secret" {
  type        = string
  description = "AutoGlue org secret."
  sensitive   = true
}

variable "autoglue_base_url" {
  type        = string
  description = "Base URL of the AutoGlue API."
}

################################
# Route53 config (AutoGlue captain domain)
################################
variable "route53_region" {
  type        = string
  description = "AWS region for the Route53 provider."
  default     = "us-west-2"
}

variable "domain_name" {
  type        = string
  description = "Domain name for the captain domain."
}

variable "route53_zone_id" {
  type        = string
  description = "Route53 hosted zone id for the domain."
}

variable "autoglue_credential_id" {
  type        = string
  description = "AutoGlue credential id referencing the Route53 credentials."
}
