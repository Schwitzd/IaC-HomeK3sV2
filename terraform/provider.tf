terraform {
  required_providers {
    helm = {
      source = "hashicorp/helm"
    }

    kubernetes = {
      source = "hashicorp/kubernetes"
    }

    infisical = {
      source  = "infisical/infisical"
      version = "~> 0.20"
    }
  }
}

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = "home"
}

provider "helm" {
  kubernetes = {
    config_path    = "~/.kube/config"
    config_context = "home"
  }
}

# Auth comes from the INFISICAL_TOKEN environment variable
provider "infisical" {
  host = var.infisical_host
}
