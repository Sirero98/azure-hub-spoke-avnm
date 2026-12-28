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
  law_name = "law-${var.project}-${var.environment}"
  kv_name  = "kv-${var.project}-${var.environment}-${random_string.kv_suffix.result}"
}
