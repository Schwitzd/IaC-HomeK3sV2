# Minimal Cilium deployment
resource "helm_release" "cilium" {
  name       = "cilium"
  namespace  = "kube-system"
  repository = "https://helm.cilium.io/"
  chart      = "cilium"
  version    = "1.20.4"

  values = [
    templatefile("${path.module}/cilium-values.yaml", {
      ipv4_native_routing_cidr = "10.42.0.0/16"
      ipv6_native_routing_cidr = "fd22:2025:6a6a:00::/56"
      k8s_service_host         = "fd12:3456:789a:14:3161:c474:a553:4ea1"
      k8s_service_port         = "6443"
    })
  ]
}

# Cilium - IP Pool & L2
resource "kubernetes_manifest" "cilium_ip" {
  manifest = yamldecode(templatefile("${path.module}/cilium-ip.yaml", {}))

  depends_on = [helm_release.cilium]
}

resource "kubernetes_manifest" "cilium_l2" {
  manifest = yamldecode(templatefile("${path.module}/cilium-l2.yaml", {}))

  depends_on = [helm_release.cilium]
}
