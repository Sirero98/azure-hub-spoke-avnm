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
  description = "Map of spoke VNets keyed by spoke name"
  type = map(object({
    address_space   = string
    workload_subnet = string
    env             = string
  }))

  validation {
    condition = alltrue([
      for name, spoke in var.spokes : contains(["prod", "nonprod"], spoke.env)
    ])
    error_message = "Each spoke env must be 'prod' or 'nonprod'."
  }
}
