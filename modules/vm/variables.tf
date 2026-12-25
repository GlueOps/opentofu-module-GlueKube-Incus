variable "name" {
  type = string
}

variable "public_key" {
  type = string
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

variable "private_ip" {
  type = string
}

variable "forward_ssh" {
  type        = bool
  default     = false
  description = "Forward port 22 of the host to this VM."
}

variable "incus_project" {
  type = string
}
