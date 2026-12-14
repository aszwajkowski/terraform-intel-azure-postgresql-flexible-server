locals {
  # Determine if the db_engine is set to mysql. If true then create a list of all the backup strings, if false then create an empty list. This list is referenced to determine the length which acts like a flag for the dynamic block
  ha_flag = var.db_engine == "postgres" ? compact([var.db_ha_standby_zone, var.db_ha_mode]) : []

  # Evaluates if a parameter wasn't supplied in the input map (someone didn't want to use it) and returns only the objects that have been configured
  db_parameters = { for parameter, value in lookup(var.db_parameters, var.db_engine, {}) : parameter => value if value != null /* object */ }

  # Determine if the db_engine is set to mysql. If true then create a list of all the maintenance strings, if false then create an empty list. This list is referenced to determine the length which acts like a flag for the dynamic block
  maintenance_flag = var.db_engine == "postgres" ? compact([var.db_maintenance_day, var.db_maintenance_hour, var.db_maintenance_minute]) : []

  # Firewall rules that are converted from a list of a map. Setting the name of the rule to the key and reconstructing it so we can use for_each instead of count
  firewall_rules = {
    for rule, value in var.db_firewall_rules : value.name => {
      start_ip_address = value.start_ip_address
      end_ip_address   = value.end_ip_address
    }
  }

  public_network_access_enabled = var.private_endpoints != null || (var.db_delegated_subnet_id != null && var.db_private_dns_zone_id != null) ? false : true
  
  role_definition_id_substring = "/providers/Microsoft.Authorization/roleDefinitions"

  resource_group_name = var.location == null ? one(data.azurerm_resource_group.rg[*].name) : var.resource_group_name
  location            = coalesce(var.location, one(data.azurerm_resource_group.rg[*].location))
}

data "azurerm_resource_group" "rg" {
  count = var.location == null ? 1 : 0

  name = var.resource_group_name
}

resource "azurerm_postgresql_flexible_server" "postgres" {
  name                   = var.db_server_name
  resource_group_name    = local.resource_group_name
  location               = local.location
  version                = var.db_engine_version
  administrator_login    = var.db_username
  administrator_password = var.db_password
  create_mode            = var.db_create_mode
  sku_name               = var.db_server_sku
  tags                   = var.tags

  # Storage
  storage_mb        = var.db_allocated_storage
  storage_tier      = var.storage_tier
  auto_grow_enabled = var.auto_grow_enabled

  # Backups
  backup_retention_days        = var.db_backup_retention_period
  geo_redundant_backup_enabled = var.db_geo_backup_enabled

  zone                              = var.db_zone
  private_dns_zone_id               = var.db_private_dns_zone_id
  delegated_subnet_id               = var.db_private_dns_zone_id != null ? var.db_delegated_subnet_id : null
  public_network_access_enabled     = local.public_network_access_enabled
  source_server_id                  = var.db_create_source_id
  point_in_time_restore_time_in_utc = var.db_create_mode == "PointInTimeRestore" && var.db_create_source_id != null ? var.db_restore_time : null

  dynamic "maintenance_window" {
    for_each = length(local.maintenance_flag) >= 1 ? { "maintenance_flag" : "" } : {}
    content {
      day_of_week  = var.db_maintenance_day
      start_hour   = var.db_maintenance_hour
      start_minute = var.db_maintenance_minute
    }
  }

  dynamic "high_availability" {
    for_each = length(local.ha_flag) >= 1 ? { "ha_flag" : "" } : {}
    content {
      mode                      = var.db_ha_mode
      standby_availability_zone = var.db_ha_standby_zone
    }
  }

  timeouts {
    create = var.db_timeouts.create
    delete = var.db_timeouts.delete
    update = var.db_timeouts.update
  }
}

resource "azurerm_postgresql_flexible_server_database" "postgres" {
  count     = var.db_name != null ? 1 : 0
  name      = var.db_name
  server_id = azurerm_postgresql_flexible_server.postgres.id
  collation = var.db_collation
  charset   = var.db_charset

  timeouts {
    create = var.db_timeouts.create
    delete = var.db_timeouts.delete
    read   = var.db_timeouts.read
  }
}

resource "azurerm_postgresql_flexible_server_firewall_rule" "firewall" {
  for_each         = local.firewall_rules
  name             = each.key
  server_id        = azurerm_postgresql_flexible_server.postgres.id
  start_ip_address = each.value.start_ip_address
  end_ip_address   = each.value.end_ip_address
}

resource "azurerm_postgresql_flexible_server_configuration" "postgres" {
  for_each  = local.db_parameters
  name      = each.key
  server_id = azurerm_postgresql_flexible_server.postgres.id
  value     = each.value.value
}

resource "azurerm_role_assignment" "postgres" {
  for_each = var.role_assignments

  name                                   = each.value.name
  scope                                  = azurerm_postgresql_flexible_server.postgres.id
  role_definition_id                     = strcontains(lower(each.value.role_definition_id_or_name), lower(local.role_definition_id_substring)) ? each.value.role_definition_id_or_name : null
  role_definition_name                   = strcontains(lower(each.value.role_definition_id_or_name), lower(local.role_definition_id_substring)) ? null : each.value.role_definition_id_or_name
  principal_id                           = each.value.principal_id
  principal_type                         = each.value.principal_type
  condition                              = each.value.condition
  condition_version                      = each.value.condition_version
  delegated_managed_identity_resource_id = each.value.delegated_managed_identity_resource_id
  description                            = each.value.description
  skip_service_principal_aad_check       = each.value.skip_service_principal_aad_check
}
