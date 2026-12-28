variable "subscription_id" {
  description = "Azure subscription ID"
  type        = string
}

variable "location" {
  description = "Azure region slug for the resources (e.g. westeurope, swedencentral, eastus)"
  type        = string
  default     = "westeurope"

  validation {
    condition     = can(regex("^[a-z0-9]+$", var.location))
    error_message = "Location must be a valid lowercase Azure region slug (e.g. 'westeurope', 'swedencentral')."
  }
}

variable "project" {
  description = "Project name for the resources"
  type        = string
}

variable "environment" {
  description = "Environment for the resources"
  type        = string
}

variable "tags" {
  description = "Tags for the resources"
  type        = map(string)
  default     = {}
}

variable "spokes" {
  description = "Spoke name => environment (prod | nonprod)"
  type        = map(string)

  validation {
    condition     = alltrue([for v in values(var.spokes) : contains(["prod", "nonprod"], v)])
    error_message = "All spoke environments must be either 'prod' or 'nonprod'."
  }
}
