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

variable "vms" {
  description = "Test VMs: name => { vnet, subnet }"
  type = map(object({
    vnet   = string
    subnet = string
  }))
}

variable "ssh_public_key_path" {
  description = "Path to the SSH public key used for the admin user"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}
