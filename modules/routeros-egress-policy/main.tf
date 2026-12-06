locals {
  non_main_egresses = {
    for name, egress in var.egresses : name => egress
    if egress.routing_table != "main"
  }

  source_default_egresses = toset([for source in values(var.sources) : source.default_egress])

  egress_has_address_list_policy = {
    for name, egress in var.egresses : name => (
      length(coalesce(try(egress.destination_prefixes, null), [])) > 0
      || length(coalesce(try(egress.destination_domains, null), [])) > 0
    )
  }

  destination_address_lists = {
    for name, egress in var.egresses :
    name => "egress-${name}"
    if local.egress_has_address_list_policy[name]
  }

  mangle_non_main_egresses = {
    for name, egress in local.non_main_egresses : name => egress
    if local.egress_has_address_list_policy[name] || contains(local.source_default_egresses, name)
  }

  egress_marks = {
    for name, egress in var.egresses : name => {
      connection = coalesce(try(egress.connection_mark, null), "to-${name}")
      routing    = coalesce(egress.routing_mark, egress.routing_table)
    }
  }

  source_allowed_egresses = {
    for source_name, source in var.sources :
    source_name => coalesce(try(source.allowed_egress, null), toset(keys(var.egresses)))
  }

  source_src_addresses = {
    for source_name, source in var.sources :
    source_name => try(trimsuffix(source.src_address, "/32"), null)
  }

  dns_name_rules = {
    for entry in flatten([
      for egress_name, egress in var.egresses : [
        for name in coalesce(try(egress.destination_domains, null), []) : {
          key          = "${egress_name}-${replace(name, ".", "-")}"
          egress_name  = egress_name
          name         = name
          address_list = local.destination_address_lists[egress_name]
          forward_to   = var.destination_domains_upstream[0]
          comment      = coalesce(try(egress.comment, null), "Egress ${egress_name}")
        }
        if local.egress_has_address_list_policy[egress_name]
      ]
    ]) : entry.key => entry
  }

  dns_resolver_egresses = {
    for name, egress in var.egresses : name => egress
    if try(egress.dns_resolver, null) != null
  }

  # Each domain in DNS wire format: every label is preceded by its length byte.
  # RouterOS rejects a NUL in a regexp, so the group has no \x00 terminator.
  dns_resolver_layer7 = {
    for name, egress in local.dns_resolver_egresses : name => {
      name = "egress-${name}-dns"
      regexp = format("(%s)", join("|", [
        for domain in egress.dns_resolver.domains : join("", [
          for label in split(".", domain) : format("\\x%02x%s", length(label), label)
        ])
      ]))
    }
  }

  dns_resolver_rules = {
    for entry in flatten([
      for egress_name, egress in local.dns_resolver_egresses : [
        for source_name, source in var.sources : [
          for index, server in egress.dns_resolver.servers : {
            key                       = "${egress_name}-${source_name}-${index}"
            egress_name               = egress_name
            in_interface              = try(source.in_interface, null)
            src_address               = local.source_src_addresses[source_name]
            to_addresses              = server
            per_connection_classifier = length(egress.dns_resolver.servers) > 1 ? "both-addresses-and-ports:${length(egress.dns_resolver.servers)}/${index}" : null
            comment                   = coalesce(try(egress.comment, null), "Egress ${egress_name}")
          }
        ]
        if contains(local.source_allowed_egresses[source_name], egress_name)
      ]
    ]) : entry.key => entry
  }

  destination_prefixes = {
    for entry in flatten([
      for egress_name, egress in var.egresses : [
        for prefix in coalesce(try(egress.destination_prefixes, null), []) : {
          key          = "${egress_name}-${replace(replace(prefix, ".", "-"), "/", "_")}"
          address_list = local.destination_address_lists[egress_name]
          address      = prefix
          comment      = coalesce(try(egress.comment, null), "Egress ${egress_name}")
        }
        if local.egress_has_address_list_policy[egress_name]
      ]
    ]) : entry.key => entry
  }

  static_route_entries = {
    for entry in flatten([
      for egress_name, egress in var.egresses : [
        for prefix in coalesce(try(egress.static_destination_prefixes, null), []) : {
          key           = "${egress_name}-${replace(replace(prefix, ".", "-"), "/", "_")}"
          egress_name   = egress_name
          dst_address   = prefix
          gateway       = egress.gateway
          routing_table = "main"
          comment       = coalesce(try(egress.comment, null), "Egress ${egress_name}")
        }
        if try(egress.gateway, null) != null
      ]
    ]) : entry.key => entry
  }

  source_local_bypasses = {
    for entry in flatten([
      for source_name, source in var.sources : [
        for index, prefix in var.local_bypass_prefixes : {
          key          = "${source_name}-${index}"
          source_name  = source_name
          in_interface = try(source.in_interface, null)
          src_address  = local.source_src_addresses[source_name]
          dst_address  = prefix
        }
      ]
    ]) : entry.key => entry
  }

  main_egress_bypasses = {
    for entry in flatten([
      for source_name, source in var.sources : [
        for egress_name, egress in var.egresses : {
          key              = "${source_name}-${egress_name}"
          source_name      = source_name
          egress_name      = egress_name
          in_interface     = try(source.in_interface, null)
          src_address      = local.source_src_addresses[source_name]
          dst_address_list = local.destination_address_lists[egress_name]
          comment          = coalesce(try(egress.comment, null), "Egress ${egress_name}")
        }
        if egress.routing_table == "main" && local.egress_has_address_list_policy[egress_name] && contains(local.source_allowed_egresses[source_name], egress_name)
      ]
    ]) : entry.key => entry
  }

  explicit_non_main_marks = {
    for entry in flatten([
      for source_name, source in var.sources : [
        for egress_name, egress in local.mangle_non_main_egresses : {
          key              = "${source_name}-${egress_name}"
          source_name      = source_name
          egress_name      = egress_name
          in_interface     = try(source.in_interface, null)
          src_address      = local.source_src_addresses[source_name]
          dst_address_list = local.destination_address_lists[egress_name]
          comment          = coalesce(try(egress.comment, null), "Egress ${egress_name}")
        }
        if local.egress_has_address_list_policy[egress_name] && contains(local.source_allowed_egresses[source_name], egress_name)
      ]
    ]) : entry.key => entry
  }

  non_main_default_sources = {
    for source_name, source in var.sources : source_name => {
      egress_name  = source.default_egress
      in_interface = source.in_interface
      src_address  = source.src_address
      comment      = coalesce(var.egresses[source.default_egress].comment, "Default egress ${source.default_egress}")
    }
    if try(var.egresses[source.default_egress].routing_table != "main", false)
  }

  routing_marks = {
    for entry in flatten([
      for source_name, source in var.sources : [
        for egress_name, egress in local.mangle_non_main_egresses : {
          key          = "${source_name}-${egress_name}"
          egress_name  = egress_name
          in_interface = try(source.in_interface, null)
          src_address  = local.source_src_addresses[source_name]
          comment      = coalesce(try(egress.comment, null), "Egress ${egress_name}")
        }
        if contains(local.source_allowed_egresses[source_name], egress_name) && (
          local.egress_has_address_list_policy[egress_name] || source.default_egress == egress_name
        )
      ]
    ]) : entry.key => entry
  }
}

resource "routeros_ip_dns_record" "egress_name" {
  for_each = local.dns_name_rules

  name            = each.value.name
  match_subdomain = true
  type            = "FWD"
  forward_to      = each.value.forward_to
  address_list    = each.value.address_list
  disabled        = false
  comment         = "${each.value.comment} DNS address-list"
}

resource "routeros_ip_firewall_layer7_protocol" "dns_resolver" {
  for_each = local.dns_resolver_layer7

  name   = each.value.name
  regexp = each.value.regexp
}

resource "routeros_ip_firewall_nat" "dns_resolver" {
  for_each = local.dns_resolver_rules

  chain                     = "dstnat"
  action                    = "dst-nat"
  protocol                  = "udp"
  dst_port                  = "53"
  dst_address_type          = "local"
  in_interface              = each.value.in_interface
  src_address               = each.value.src_address
  layer7_protocol           = routeros_ip_firewall_layer7_protocol.dns_resolver[each.value.egress_name].name
  per_connection_classifier = each.value.per_connection_classifier
  to_addresses              = each.value.to_addresses
  to_ports                  = "53"
  comment                   = "${each.value.comment} DNS resolver"
}

resource "routeros_ip_firewall_addr_list" "destination" {
  for_each = local.destination_prefixes

  list    = each.value.address_list
  address = each.value.address
  comment = "${each.value.comment} destination"
}

resource "routeros_routing_table" "egress" {
  for_each = local.mangle_non_main_egresses

  name = each.value.routing_table
  fib  = true
}

resource "routeros_ip_route" "egress_default" {
  for_each = local.mangle_non_main_egresses

  dst_address   = "0.0.0.0/0"
  gateway       = each.value.gateway
  routing_table = each.value.routing_table
  comment       = coalesce(try(each.value.comment, null), "Egress ${each.key}")

  depends_on = [routeros_routing_table.egress]
}

resource "routeros_routing_rule" "default_egress_only" {
  for_each = local.non_main_default_sources

  # Apply the same terminal lookup to explicit and default traffic using this mark.
  action       = "lookup-only-in-table"
  interface    = each.value.in_interface
  src_address  = each.value.src_address == null || can(cidrhost(each.value.src_address, 0)) ? each.value.src_address : "${each.value.src_address}/32"
  routing_mark = local.egress_marks[each.value.egress_name].routing
  table        = routeros_routing_table.egress[each.value.egress_name].name
  comment      = "Keep ${each.key} traffic in its default egress table"
}

resource "routeros_ip_route" "static_egress" {
  for_each = local.static_route_entries

  dst_address   = each.value.dst_address
  gateway       = each.value.gateway
  routing_table = each.value.routing_table
  comment       = "${each.value.comment} static egress"
}

resource "routeros_ip_firewall_mangle" "local_bypass" {
  for_each = length(local.mangle_non_main_egresses) > 0 ? local.source_local_bypasses : {}

  action       = "accept"
  chain        = var.chain
  in_interface = each.value.in_interface
  src_address  = each.value.src_address
  dst_address  = each.value.dst_address
  comment      = "Bypass policy routing for local destination"
}

resource "routeros_ip_firewall_mangle" "router_local_bypass" {
  for_each = local.non_main_default_sources

  # Prerouting mangle sees router-local DNS before dstnat. Leave it unmarked
  # so main can route the translated packet to the DNS resolver's local link.
  action           = "accept"
  chain            = var.chain
  in_interface     = each.value.in_interface
  src_address      = local.source_src_addresses[each.key]
  dst_address_type = "local"
  comment          = "Bypass policy routing for traffic to the router"
}

resource "routeros_ip_firewall_mangle" "main_egress_bypass" {
  for_each = length(local.mangle_non_main_egresses) > 0 ? local.main_egress_bypasses : {}

  action           = "accept"
  chain            = var.chain
  in_interface     = each.value.in_interface
  src_address      = each.value.src_address
  dst_address_list = each.value.dst_address_list
  comment          = "${each.value.comment} policy bypass"

  depends_on = [
    routeros_ip_firewall_addr_list.destination,
    routeros_ip_firewall_mangle.local_bypass,
  ]
}

resource "routeros_ip_firewall_mangle" "explicit_non_main_connection" {
  for_each = local.explicit_non_main_marks

  action              = "mark-connection"
  chain               = var.chain
  in_interface        = each.value.in_interface
  src_address         = each.value.src_address
  dst_address_list    = each.value.dst_address_list
  connection_state    = "new"
  connection_mark     = "no-mark"
  new_connection_mark = local.egress_marks[each.value.egress_name].connection
  passthrough         = true
  comment             = "${each.value.comment} mark connection"

  depends_on = [
    routeros_ip_firewall_addr_list.destination,
    routeros_ip_firewall_mangle.local_bypass,
    routeros_ip_firewall_mangle.router_local_bypass,
    routeros_ip_firewall_mangle.main_egress_bypass,
  ]
}

resource "routeros_ip_firewall_mangle" "default_connection" {
  for_each = local.non_main_default_sources

  action              = "mark-connection"
  chain               = var.chain
  in_interface        = each.value.in_interface
  src_address         = local.source_src_addresses[each.key]
  connection_state    = "new"
  connection_mark     = "no-mark"
  new_connection_mark = local.egress_marks[each.value.egress_name].connection
  passthrough         = true
  comment             = "${each.value.comment} mark connection"

  depends_on = [
    routeros_ip_firewall_mangle.local_bypass,
    routeros_ip_firewall_mangle.router_local_bypass,
    routeros_ip_firewall_mangle.main_egress_bypass,
    routeros_ip_firewall_mangle.explicit_non_main_connection,
    routeros_routing_rule.default_egress_only,
  ]
}

resource "routeros_ip_firewall_mangle" "routing" {
  for_each = local.routing_marks

  action           = "mark-routing"
  chain            = var.chain
  in_interface     = each.value.in_interface
  src_address      = each.value.src_address
  connection_mark  = local.egress_marks[each.value.egress_name].connection
  new_routing_mark = local.egress_marks[each.value.egress_name].routing
  passthrough      = false
  comment          = "${each.value.comment} mark routing"

  depends_on = [
    routeros_ip_firewall_mangle.explicit_non_main_connection,
    routeros_ip_firewall_mangle.default_connection,
    routeros_ip_route.egress_default,
  ]
}

locals {
  mangle_rule_ids = concat(
    [for rule in routeros_ip_firewall_mangle.local_bypass : rule.id],
    [for rule in routeros_ip_firewall_mangle.router_local_bypass : rule.id],
    [for rule in routeros_ip_firewall_mangle.main_egress_bypass : rule.id],
    [for rule in routeros_ip_firewall_mangle.explicit_non_main_connection : rule.id],
    [for rule in routeros_ip_firewall_mangle.default_connection : rule.id],
    [for rule in routeros_ip_firewall_mangle.routing : rule.id],
  )
}

# Creation dependencies cannot reorder rules already on the router.
resource "routeros_move_items" "mangle_order" {
  count = length(local.mangle_rule_ids) > 1 ? 1 : 0

  resource_path = "/ip/firewall/mangle"
  sequence      = local.mangle_rule_ids
}
