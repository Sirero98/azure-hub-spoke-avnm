resource "random_string" "kv_suffix" {
  length  = 4
  upper   = false
  special = false
}

data "azurerm_client_config" "current" {}

resource "azurerm_key_vault" "kv" {
  #checkov:skip=CKV_AZURE_42:Purge protection disabled intentionally so ephemeral lab vaults can be purged and recreated cleanly
  #checkov:skip=CKV_AZURE_110:Purge protection disabled intentionally so ephemeral lab vaults can be purged and recreated cleanly
  #checkov:skip=CKV_AZURE_109:Data plane gated by Entra ID RBAC without self-hosted VNet runners
  #checkov:skip=CKV_AZURE_189:Public network access kept for CLI/CI execution; anonymous access is blocked by Entra ID RBAC
  #checkov:skip=CKV2_AZURE_32:Private Endpoint omitted for cost control and CLI reachability in a temporary lab
  name                       = local.kv_name
  location                   = azurerm_resource_group.rg.location
  resource_group_name        = azurerm_resource_group.rg.name
  rbac_authorization_enabled = true
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  soft_delete_retention_days = 7
  purge_protection_enabled   = false
  tags                       = local.tags
}

resource "azurerm_role_assignment" "kv_secrets_officer" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

ephemeral "random_password" "vpn_psk" {
  length  = 32
  special = false
}

resource "time_offset" "psk_expiry" {
  offset_days = 365
}

resource "azurerm_key_vault_secret" "psk_vpn" {
  name             = "vpn-psk-hub-onprem"
  value_wo         = ephemeral.random_password.vpn_psk.result
  value_wo_version = 1
  content_type     = "text/plain"
  expiration_date  = time_offset.psk_expiry.rfc3339
  key_vault_id     = azurerm_key_vault.kv.id

  depends_on = [
    azurerm_role_assignment.kv_secrets_officer
  ]
}
