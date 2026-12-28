resource "azurerm_virtual_network" "vnet_hub" {
  name                = local.vnet_hub_name
  location            = data.azurerm_resource_group.rg.location
  resource_group_name = data.azurerm_resource_group.rg.name
  address_space       = [var.hub_address_space]

  tags = local.tags
}

resource "azurerm_subnet" "hub" {
  #checkov:skip=CKV2_AZURE_31:Hub contains dedicated Azure service subnets (AzureFirewallSubnet, AzureFirewallManagementSubnet, GatewaySubnet) where NSGs are unsupported or discouraged by Azure
  for_each = var.hub_subnets

  name                 = each.key
  resource_group_name  = data.azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet_hub.name
  address_prefixes     = [each.value]
}
