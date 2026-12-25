output "private_ip" {
  # The address the VM was created with, which var.private_ip may no longer match.
  value = one([for d in incus_instance.vm.device : d.properties["ipv4.address"] if d.name == "eth0"])
  # So that nothing registers the VM with AutoGlue before its first boot is over.
  depends_on = [time_sleep.first_boot]
}

output "replaced" {
  value       = time_sleep.first_boot.id
  description = "Changes only when the VM is replaced."
}
