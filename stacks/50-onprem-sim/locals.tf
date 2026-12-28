locals {
  rg_name = "rg-${var.project}-${var.environment}"
  tags = merge(
    var.tags,
    {
      project     = "azure-${var.project}-avnm"
      environment = var.environment
      managed_by  = "terraform"
    }
  )
  vnet_onprem_name  = "vnet-onprem"
  vpngw_onprem_name = "vpngw-onprem"
  vpngw_hub_name    = "vpngw-hub"
  psk_secret_name   = "vpn-psk-hub-onprem"
}
