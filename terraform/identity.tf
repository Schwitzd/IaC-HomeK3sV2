# Machine identity used by External Secrets Operator on the Home cluster.
resource "infisical_identity" "eso_home" {
  name   = "eso-home"
  role   = "no-access"
  org_id = var.infisical_org_id
}

resource "infisical_identity_universal_auth" "eso_home" {
  identity_id = infisical_identity.eso_home.id
}

resource "infisical_identity_universal_auth_client_secret" "eso_home" {
  identity_id = infisical_identity.eso_home.id
  description = "External Secrets Operator (Home cluster)"

  depends_on = [infisical_identity_universal_auth.eso_home]
}

# Built-in read-only role: custom roles (path/env scoping) are a paid feature,
# so the identity gets the project-wide "viewer" role instead.
resource "infisical_project_identity" "eso_home" {
  project_id  = var.infisical_workspace_id
  identity_id = infisical_identity.eso_home.id

  roles = [
    {
      role_slug = "viewer"
    }
  ]
}

# Credentials read by the ClusterSecretStore of External Secrets Operator, which is deployed with GitOps.
# The secret must exist before the operator syncs, it is the only secret the cluster needs from the bootstrap.
resource "kubernetes_secret_v1" "auth_infisical" {
  metadata {
    name      = "auth-infisical"
    namespace = kubernetes_namespace_v1.namespaces["secrets"].metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    clientId     = infisical_identity_universal_auth_client_secret.eso_home.client_id
    clientSecret = infisical_identity_universal_auth_client_secret.eso_home.client_secret
  }
  data_wo_revision = 1

  depends_on = [infisical_project_identity.eso_home]
}
