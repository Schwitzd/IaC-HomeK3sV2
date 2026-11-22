variable "infisical_host" {
  description = "The Infisical host URL"
  type        = string
  default     = "https://eu.infisical.com"
}

variable "infisical_workspace_id" {
  description = "The Infisical project (workspace) ID holding the Home cluster secrets"
  type        = string
}

variable "infisical_env_slug" {
  description = "The Infisical environment slug to read secrets from"
  type        = string
  default     = "prod"
}

variable "infisical_org_id" {
  description = "The Infisical organization ID the machine identity is created in"
  type        = string
}
