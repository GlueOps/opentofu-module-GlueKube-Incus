variable "name" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "role" {
  type = string
}

variable "node_count" {
  type = number
}

variable "vcpu" {
  type = number
}

variable "ram_gb" {
  type = number
}

variable "disk_gb" {
  type = number
}

variable "private_ips" {
  type        = list(string)
  description = "Reserved addresses, by node index."
}

variable "attached" {
  type = bool
}

variable "kubernetes_labels" {
  type = map(string)
}

variable "kubernetes_annotations" {
  type = map(string)
}

variable "kubernetes_taints" {
  type = list(object({
    key    = string
    value  = string
    effect = string
  }))
}

variable "incus_project" {
  type = string
}
