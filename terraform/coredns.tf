# Minimal CoreDNS deployment
# K3s is installed without its packaged CoreDNS, the cluster DNS addresses are the ones the kubelet is configured with
resource "helm_release" "coredns" {
  name            = "coredns"
  namespace       = "kube-system"
  repository      = "https://coredns.github.io/helm"
  chart           = "coredns"
  version         = "1.50.10"
  cleanup_on_fail = true

  values = [
    templatefile("${path.module}/coredns-values.yaml", {
      coredns_ipv4 = "10.43.0.10"
      coredns_ipv6 = "fd22:2025:6a6a:ff::a"
    })
  ]

  depends_on = [helm_release.cilium]
}
