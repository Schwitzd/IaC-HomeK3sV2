# Infisical paths
data "infisical_secrets" "argocd_admin" {
  workspace_id = var.infisical_workspace_id
  env_slug     = var.infisical_env_slug
  folder_path  = "/argocd/admin"
}

data "infisical_secrets" "argocd_github" {
  workspace_id = var.infisical_workspace_id
  env_slug     = var.infisical_env_slug
  folder_path  = "/argocd/github"
}

# ArgoCD - Bootstrap deployment
resource "helm_release" "argocd" {
  name            = "argocd"
  namespace       = kubernetes_namespace_v1.namespaces["argocd"].metadata[0].name
  chart           = "argo-cd"
  repository      = "https://argoproj.github.io/argo-helm"
  version         = "10.14.0"
  cleanup_on_fail = true

  values = [
    yamlencode(yamldecode(templatefile("${path.module}/argocd/values.yaml", {
      argocd_domain                = "argocd.home.schwitzd.me"
      argocd_server_admin_password = bcrypt(data.infisical_secrets.argocd_admin.secrets["password"].value)
    })))
  ]

  depends_on = [
    kubernetes_namespace_v1.namespaces["argocd"]
  ]
}

# ArgoCD - GitOps Repository
# A repository secret is used instead of the argocd provider, so no login to the Argo CD API is needed
resource "kubernetes_secret_v1" "argocd_repository_gitops" {
  metadata {
    name      = "argocd-repo-gitops-home"
    namespace = kubernetes_namespace_v1.namespaces["argocd"].metadata[0].name
    labels = {
      "argocd.argoproj.io/secret-type" = "repository"
    }
  }

  type = "Opaque"

  data_wo = {
    name     = "GitOps-Home"
    type     = "git"
    url      = data.infisical_secrets.argocd_github.secrets["github_repo"].value
    username = data.infisical_secrets.argocd_github.secrets["github_username"].value
    password = data.infisical_secrets.argocd_github.secrets["github_pat"].value
  }
  data_wo_revision = 2

  depends_on = [
    helm_release.argocd
  ]
}

# ArgoCD - ApplicationSet Home apps autodiscovery
resource "kubernetes_manifest" "apps_autodiscovery_home" {
  manifest = yamldecode(file("${path.module}/argocd/apps-autodiscovery-home.yaml"))

  depends_on = [
    helm_release.argocd,
    kubernetes_secret_v1.argocd_repository_gitops,
  ]
}
