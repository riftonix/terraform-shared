mock_provider "routeros" {}

variables {
  sources = {
    alice = {
      in_interface   = "wg-clients"
      src_address    = "172.16.20.2/32"
      allowed_egress = ["ru", "kz", "riftonix"]
      default_egress = "ru"
    }
    bob = {
      in_interface   = "wg-clients"
      src_address    = "172.16.20.3/32"
      allowed_egress = ["ru", "kz"]
    }
    carol = {
      in_interface = "wg-clients"
      src_address  = "172.16.20.4/32"
    }
  }

  egresses = {
    ru = {}
    kz = {
      routing_table       = "to-kz"
      gateway             = "172.18.0.6"
      destination_domains = ["example.com", "sub.example.org"]
    }
    riftonix = {
      routing_table        = "to-riftonix"
      gateway              = "172.18.0.2"
      destination_prefixes = ["10.0.0.0/8"]
      dns_resolver = {
        domains = [
          "riftonix.local",
          "riftonix.tech",
          "riftonix.ru",
          "riftonixech.ru",
          "riftonix.cloud",
          "riftonix.intranet",
          "ittds.tech",
          "trekmark.ru",
          "riftonix.team",
        ]
        servers = ["10.77.103.241", "10.77.103.242"]
      }
    }
  }
}

run "layer7_regexp_for_riftonix_domains" {
  command = plan

  assert {
    condition     = routeros_ip_firewall_layer7_protocol.dns_resolver["riftonix"].name == "egress-riftonix-dns"
    error_message = "The layer7 protocol must be named egress-<name>-dns."
  }

  assert {
    condition     = routeros_ip_firewall_layer7_protocol.dns_resolver["riftonix"].regexp == "(\\x08riftonix\\x05local|\\x08riftonix\\x04tech|\\x08riftonix\\x02ru|\\x0briftonixech\\x02ru|\\x08riftonix\\x05cloud|\\x08riftonix\\x08intranet|\\x05ittds\\x04tech|\\x08trekmark\\x02ru|\\x08riftonix\\x04team)"
    error_message = "The layer7 regexp must encode the domains in DNS wire format."
  }

  assert {
    condition     = keys(routeros_ip_firewall_layer7_protocol.dns_resolver) == ["riftonix"]
    error_message = "Only egresses with dns_resolver get a layer7 protocol."
  }
}

run "layer7_length_byte_in_hex" {
  command = plan

  variables {
    egresses = {
      ru = {}
      long = {
        dns_resolver = {
          domains = ["abcdefghijklmnopqrstuv.ru"]
          servers = ["192.0.2.1"]
        }
      }
    }
  }

  assert {
    condition     = routeros_ip_firewall_layer7_protocol.dns_resolver["long"].regexp == "(\\x16abcdefghijklmnopqrstuv\\x02ru)"
    error_message = "The length byte must be two lowercase hex digits."
  }
}

run "dstnat_rules_per_allowed_source_and_server" {
  command = plan

  assert {
    condition     = toset(keys(routeros_ip_firewall_nat.dns_resolver)) == toset(["riftonix-alice-0", "riftonix-alice-1", "riftonix-carol-0", "riftonix-carol-1"])
    error_message = "There must be one dstnat rule per allowed source and server, and none for sources without the egress."
  }

  assert {
    condition = alltrue([
      for rule in routeros_ip_firewall_nat.dns_resolver :
      rule.chain == "dstnat" && rule.action == "dst-nat" && rule.protocol == "udp" && rule.dst_port == "53"
      && rule.dst_address_type == "local" && rule.in_interface == "wg-clients" && rule.layer7_protocol == "egress-riftonix-dns"
      && rule.to_ports == "53" && rule.comment == "Egress riftonix DNS resolver"
    ])
    error_message = "Each dstnat rule must redirect UDP DNS queries to the router matching the layer7 protocol."
  }

  assert {
    condition = (
      routeros_ip_firewall_nat.dns_resolver["riftonix-alice-0"].src_address == "172.16.20.2"
      && routeros_ip_firewall_nat.dns_resolver["riftonix-alice-0"].to_addresses == "10.77.103.241"
      && routeros_ip_firewall_nat.dns_resolver["riftonix-alice-0"].per_connection_classifier == "both-addresses-and-ports:2/0"
      && routeros_ip_firewall_nat.dns_resolver["riftonix-alice-1"].to_addresses == "10.77.103.242"
      && routeros_ip_firewall_nat.dns_resolver["riftonix-alice-1"].per_connection_classifier == "both-addresses-and-ports:2/1"
      && routeros_ip_firewall_nat.dns_resolver["riftonix-carol-1"].src_address == "172.16.20.4"
    )
    error_message = "Each rule must carry its source address, its server and the PCC share of that server."
  }
}

run "no_pcc_with_one_server" {
  command = plan

  variables {
    egresses = {
      ru = {}
      riftonix = {
        routing_table = "to-riftonix"
        gateway       = "172.18.0.2"
        dns_resolver = {
          domains = ["riftonix.ru"]
          servers = ["10.77.103.241"]
        }
      }
    }
  }

  assert {
    condition     = toset(keys(routeros_ip_firewall_nat.dns_resolver)) == toset(["riftonix-alice-0", "riftonix-carol-0"])
    error_message = "With one server there must be one rule per allowed source."
  }

  assert {
    condition     = alltrue([for rule in routeros_ip_firewall_nat.dns_resolver : rule.per_connection_classifier == null])
    error_message = "With one server the rules must not use PCC."
  }
}

run "no_redirection_without_dns_resolver" {
  command = plan

  variables {
    egresses = {
      ru = {}
      kz = {
        routing_table       = "to-kz"
        gateway             = "172.18.0.6"
        destination_domains = ["example.com"]
      }
    }
  }

  assert {
    condition     = length(routeros_ip_firewall_layer7_protocol.dns_resolver) == 0 && length(routeros_ip_firewall_nat.dns_resolver) == 0
    error_message = "Without dns_resolver there must be no layer7 protocol and no dstnat rule."
  }
}

run "destination_domains_records" {
  command = plan

  assert {
    condition     = toset(keys(routeros_ip_dns_record.egress_name)) == toset(["kz-example-com", "kz-sub-example-org"])
    error_message = "destination_domains must produce the record keys of dns_names, and dns_resolver must add no record."
  }

  assert {
    condition = (
      routeros_ip_dns_record.egress_name["kz-sub-example-org"].name == "sub.example.org"
      && routeros_ip_dns_record.egress_name["kz-sub-example-org"].match_subdomain == true
      && routeros_ip_dns_record.egress_name["kz-sub-example-org"].type == "FWD"
      && routeros_ip_dns_record.egress_name["kz-sub-example-org"].forward_to == "1.1.1.1"
      && routeros_ip_dns_record.egress_name["kz-sub-example-org"].address_list == "egress-kz"
      && routeros_ip_dns_record.egress_name["kz-sub-example-org"].disabled == false
      && routeros_ip_dns_record.egress_name["kz-sub-example-org"].comment == "Egress kz DNS address-list"
    )
    error_message = "destination_domains must produce the record attributes of dns_names."
  }

  assert {
    condition     = output.destination_address_lists == { kz = "egress-kz", riftonix = "egress-riftonix" }
    error_message = "dns_resolver must not change the address lists."
  }

  assert {
    condition     = toset(keys(routeros_ip_firewall_addr_list.destination)) == toset(["riftonix-10-0-0-0_8"])
    error_message = "dns_resolver must add nothing to the address list."
  }
}

run "destination_domains_upstream" {
  command = plan

  variables {
    destination_domains_upstream = ["9.9.9.9", "1.1.1.1"]
  }

  assert {
    condition     = alltrue([for record in routeros_ip_dns_record.egress_name : record.forward_to == "9.9.9.9"])
    error_message = "The records must forward to the first upstream."
  }
}

run "reject_empty_domains" {
  command = plan

  variables {
    egresses = {
      ru = {}
      riftonix = {
        dns_resolver = {
          domains = []
          servers = ["10.77.103.241"]
        }
      }
    }
  }

  expect_failures = [var.egresses]
}

run "reject_empty_servers" {
  command = plan

  variables {
    egresses = {
      ru = {}
      riftonix = {
        dns_resolver = {
          domains = ["riftonix.ru"]
          servers = []
        }
      }
    }
  }

  expect_failures = [var.egresses]
}

run "reject_server_with_prefix_length" {
  command = plan

  variables {
    egresses = {
      ru = {}
      riftonix = {
        dns_resolver = {
          domains = ["riftonix.ru"]
          servers = ["10.77.103.241/32"]
        }
      }
    }
  }

  expect_failures = [var.egresses]
}

run "reject_uppercase_domain" {
  command = plan

  variables {
    egresses = {
      ru = {}
      riftonix = {
        dns_resolver = {
          domains = ["RIFTONIX.ru"]
          servers = ["10.77.103.241"]
        }
      }
    }
  }

  expect_failures = [var.egresses]
}

run "source_defaults_and_rule_order" {
  command = apply

  variables {
    local_bypass_prefixes = ["192.168.10.0/24"]
    sources = {
      aicliproxy = {
        in_interface   = "wg-clients"
        src_address    = "172.16.20.7/32"
        allowed_egress = ["ru", "kz", "riftonix"]
        default_egress = "kz"
      }
      alice = {
        src_address    = "172.16.20.2"
        default_egress = "default-only"
      }
      bob = {
        src_address = "172.16.20.3"
      }
      carol = {
        src_address    = "172.16.20.4"
        default_egress = "ru"
      }
    }
    egresses = {
      ru = {
        destination_prefixes = ["192.0.2.0/24"]
      }
      kz = {
        routing_table       = "to-kz"
        gateway             = "172.18.0.6"
        destination_domains = ["example.com"]
      }
      riftonix = {
        routing_table        = "to-riftonix"
        gateway              = "172.18.0.2"
        destination_prefixes = ["10.0.0.0/8"]
        dns_resolver = {
          domains = ["riftonix.local"]
          servers = ["172.18.0.2"]
        }
      }
      default-only = {
        routing_table = "alternate"
        gateway       = "192.168.10.2"
      }
      unused = {
        routing_table = "to-unused"
        gateway       = "192.168.10.3"
      }
    }
  }

  assert {
    condition = (
      toset(keys(routeros_ip_firewall_mangle.default_connection)) == toset(["aicliproxy", "alice"])
      && routeros_ip_firewall_mangle.default_connection["aicliproxy"].new_connection_mark == "to-kz"
      && routeros_ip_firewall_mangle.default_connection["aicliproxy"].connection_mark == "no-mark"
      && routeros_ip_firewall_mangle.default_connection["aicliproxy"].passthrough
      && routeros_ip_firewall_mangle.routing["aicliproxy-kz"].connection_mark == "to-kz"
      && !routeros_ip_firewall_mangle.routing["aicliproxy-kz"].passthrough
    )
    error_message = "Only non-main defaults must mark unmarked connections and let the first packet reach the routing rule."
  }

  assert {
    condition = (
      output.routing_tables["default-only"] == "alternate"
      && routeros_ip_route.egress_default["default-only"].routing_table == "alternate"
      && routeros_ip_route.egress_default["default-only"].dst_address == "0.0.0.0/0"
      && routeros_ip_firewall_mangle.routing["alice-default-only"].new_routing_mark == "alternate"
      && !contains(keys(output.routing_tables), "unused")
      && !contains(keys(output.destination_address_lists), "default-only")
      && !contains(keys(routeros_ip_firewall_mangle.routing), "bob-default-only")
    )
    error_message = "An egress used only as a default needs a table and a default route, and must be applied only to its sources."
  }

  assert {
    condition = (
      toset(keys(routeros_routing_rule.default_egress_only)) == toset(["aicliproxy", "alice"])
      && routeros_routing_rule.default_egress_only["aicliproxy"].action == "lookup-only-in-table"
      && routeros_routing_rule.default_egress_only["aicliproxy"].routing_mark == "to-kz"
      && routeros_routing_rule.default_egress_only["aicliproxy"].table == "to-kz"
      && routeros_routing_rule.default_egress_only["aicliproxy"].interface == "wg-clients"
      && routeros_routing_rule.default_egress_only["aicliproxy"].src_address == "172.16.20.7/32"
      && routeros_routing_rule.default_egress_only["alice"].src_address == "172.16.20.2/32"
      && routeros_ip_firewall_mangle.explicit_non_main_connection["aicliproxy-kz"].new_connection_mark == "to-kz"
    )
    error_message = "KZ traffic from aicliproxy must use a terminal lookup for both paths, scoped to its address and interface."
  }

  assert {
    condition = (
      routeros_ip_firewall_mangle.router_local_bypass["aicliproxy"].dst_address_type == "local"
      && routeros_ip_firewall_mangle.router_local_bypass["aicliproxy"].action == "accept"
      && routeros_ip_firewall_mangle.main_egress_bypass["aicliproxy-ru"].action == "accept"
      && routeros_ip_firewall_mangle.explicit_non_main_connection["aicliproxy-riftonix"].dst_address_list == "egress-riftonix"
      && routeros_ip_firewall_nat.dns_resolver["riftonix-aicliproxy-0"].to_addresses == "172.18.0.2"
    )
    error_message = "Keep explicit destinations and router-local traffic, including DNS redirection, on their intended paths."
  }

  assert {
    condition = routeros_move_items.mangle_order[0].resource_path == "/ip/firewall/mangle" && routeros_move_items.mangle_order[0].sequence == tolist(concat(
      [for rule in routeros_ip_firewall_mangle.local_bypass : rule.id],
      [for rule in routeros_ip_firewall_mangle.router_local_bypass : rule.id],
      [for rule in routeros_ip_firewall_mangle.main_egress_bypass : rule.id],
      [for rule in routeros_ip_firewall_mangle.explicit_non_main_connection : rule.id],
      [for rule in routeros_ip_firewall_mangle.default_connection : rule.id],
      [for rule in routeros_ip_firewall_mangle.routing : rule.id],
    ))
    error_message = "RouterOS must order bypasses first, then explicit connection marks, default marks and routing marks."
  }
}

run "reject_unknown_source_default" {
  command = plan

  variables {
    sources = {
      alice = {
        in_interface   = "wg-clients"
        default_egress = "unknown"
      }
    }
  }

  expect_failures = [var.sources]
}

run "reject_disallowed_source_default" {
  command = plan

  variables {
    sources = {
      alice = {
        in_interface   = "wg-clients"
        allowed_egress = ["ru"]
        default_egress = "kz"
      }
    }
  }

  expect_failures = [var.sources]
}
