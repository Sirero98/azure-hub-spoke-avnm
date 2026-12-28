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
  fw_policy_name = "fwpol-hub"
}
