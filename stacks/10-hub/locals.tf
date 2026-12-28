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
  vnet_hub_name    = "vnet-hub"
  law_name         = "law-${var.project}-${var.environment}"
  pip_fw_name      = "pip-fw-hub"
  pip_fw_mgmt_name = "pip-fw-hub-mgmt"
  fw_policy_name   = "fwpol-hub"
  fw_name          = "fw-hub"
  fw_log_categories = [
    "AZFWNetworkRule",
    "AZFWApplicationRule",
    "AZFWNatRule",
    "AZFWThreatIntel"
  ]
  vpngw_hub_name = "vpngw-hub"
  bas_name       = "bas-hub"
  pip_bas_name   = "pip-bas-hub"
}
