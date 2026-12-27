mock_provider "routeros" {}

variables {
  name = "ovpn-example"
  egress = {
    name          = "example"
    routing_table = "main"
  }
}

run "config_from_path" {
  command = plan

  variables {
    ovpn_config_path = "./tests/fixtures/sample.ovpn"
  }

  assert {
    condition     = routeros_file.ovpn_config.name == "ovpn-example.ovpn"
    error_message = "The uploaded RouterOS file must be named <name>.ovpn."
  }

  assert {
    condition     = routeros_file.ovpn_config.contents == file("./tests/fixtures/sample.ovpn")
    error_message = "The uploaded file contents must match the local .ovpn file."
  }

  assert {
    condition = routeros_system_script.import_ovpn.launch_trigger == sha1(jsonencode({
      file                      = filesha256("./tests/fixtures/sample.ovpn")
      name                      = "ovpn-example"
      skip_cert_import          = false
      set_imported_certificate  = true
      verify_server_certificate = true
      version                   = 13
    }))
    error_message = "launch_trigger must hash the file SHA-256 identically to 0.1.0."
  }
}

run "config_from_content_matches_path_trigger" {
  command = plan

  variables {
    ovpn_config_content = "client\ndev tun\nproto tcp\nremote vpn.example.com 1194\n"
  }

  assert {
    condition     = nonsensitive(routeros_file.ovpn_config.contents == file("./tests/fixtures/sample.ovpn"))
    error_message = "The uploaded file contents must match the inline ovpn_config_content."
  }

  assert {
    condition = routeros_system_script.import_ovpn.launch_trigger == sha1(jsonencode({
      file                      = filesha256("./tests/fixtures/sample.ovpn")
      name                      = "ovpn-example"
      skip_cert_import          = false
      set_imported_certificate  = true
      verify_server_certificate = true
      version                   = 13
    }))
    error_message = "Inline ovpn_config_content with identical bytes must produce the same launch_trigger as ovpn_config_path."
  }
}

run "neither_path_nor_content" {
  command = plan

  expect_failures = [var.ovpn_config_content]
}

run "both_path_and_content" {
  command = plan

  variables {
    ovpn_config_path    = "./tests/fixtures/sample.ovpn"
    ovpn_config_content = "client\n"
  }

  expect_failures = [var.ovpn_config_content]
}

run "empty_path" {
  command = plan

  variables {
    ovpn_config_path = "   "
  }

  expect_failures = [var.ovpn_config_path]
}

run "empty_content" {
  command = plan

  variables {
    ovpn_config_content = "  \n"
  }

  expect_failures = [var.ovpn_config_content]
}
