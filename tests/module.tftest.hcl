# Every provider is mocked: no Incus host or credentials needed.

mock_provider "incus" {}

mock_provider "autoglue" {}

mock_provider "time" {}

variables {
  provider_credentials = { name = "incus", endpoint = "https://203.0.113.10:8443", config_dir = "./tests/fixtures/incus" }
  incus_config         = { public_ip_address = "203.0.113.10" }
  cluster_metadata     = { calico_network_calico_cidr = "172.16.0.0/16", network_service_cidr = "192.168.0.0/16" }
  autoglue = {
    autoglue_cluster_name = "test"
    credentials           = { autoglue_key = "x", autoglue_org_secret = "x", base_url = "https://example.invalid" }
    route_53_config       = { aws_region = "us-west-2", domain_name = "example.invalid", zone_id = "Z0", credential_id = "x" }
  }
  node_pools = [
    { name = "control-1", role = "master", node_count = 3, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 20 },
    { name = "workers-1", role = "worker", node_count = 2, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 30 },
  ]
}

run "builds_the_cluster" {
  assert {
    condition     = toset(autoglue_record_set.cluster_record.values) == toset(["10.10.0.20", "10.10.0.21", "10.10.0.22"])
    error_message = "ctrp must list every attached master"
  }
  assert {
    condition     = autoglue_server.bastion.private_ip_address == "10.10.0.10" && autoglue_server.bastion.public_ip_address == "203.0.113.10"
    error_message = "the bastion must be registered under its private address and the host's public one"
  }
}

run "rotated_out_masters_leave_ctrp" {
  variables {
    node_pools = [
      { name = "control-1", role = "master", node_count = 3, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 20, attached = false },
      { name = "control-2", role = "master", node_count = 3, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 50 },
      { name = "workers-1", role = "worker", node_count = 2, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 30 },
    ]
  }
  assert {
    condition     = toset(autoglue_record_set.cluster_record.values) == toset(["10.10.0.50", "10.10.0.51", "10.10.0.52"])
    error_message = "ctrp must drop detached masters"
  }
}

run "changed_ip_offset_keeps_a_running_node_address" {
  variables {
    node_pools = [
      { name = "control-2", role = "master", node_count = 3, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 60 },
      { name = "workers-1", role = "worker", node_count = 2, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 30 },
    ]
  }
  assert {
    condition     = toset(autoglue_record_set.cluster_record.values) == toset(["10.10.0.50", "10.10.0.51", "10.10.0.52"])
    error_message = "an existing node must keep the address it was created with"
  }
}

run "rejects_overlapping_addresses" {
  command = plan
  variables {
    node_pools = [
      { name = "control-1", role = "master", node_count = 3, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 20 },
      { name = "workers-1", role = "worker", node_count = 2, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 22 },
    ]
  }
  expect_failures = [var.node_pools]
}

run "rejects_addresses_in_the_dhcp_range" {
  command = plan
  variables {
    node_pools = [
      { name = "control-1", role = "master", node_count = 3, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 198 },
    ]
  }
  expect_failures = [var.node_pools]
}

run "rejects_an_even_master_pool" {
  command = plan
  variables {
    node_pools = [
      { name = "control-1", role = "master", node_count = 2, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 20 },
    ]
  }
  expect_failures = [var.node_pools]
}

run "rejects_no_attached_master" {
  command = plan
  variables {
    node_pools = [
      { name = "control-1", role = "master", node_count = 3, vcpu = 4, ram_gb = 4, disk_gb = 30, ip_offset = 20, attached = false },
    ]
  }
  expect_failures = [var.node_pools]
}
