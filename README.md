# IaC-Home

This repository documents and automates the setup of my **Home Cluster** using **IaC** and **Argo CD**. It replaces the [farm cluster](https://github.com/Schwitzd/IaC-HomeK3s), and it is the always-on arm of my infrastructure that lives in the home network. It can reach the internet, for example to pull images and request certificates, but it is not exposed to it: the [VPS](https://github.com/Schwitzd/IaC-VPSk3s) is the internet-facing one.

The farm was an amazing way to learn Kubernetes, but day to day it was not bringing any real value to my home infrastructure: three nodes, distributed storage, and a shutdown and startup routine I had to babysit. This is the more sustainable reshape. A single node that I can keep running 24/7 for real use cases, without the shutdown-startup nightmares.

The cluster runs on my **MikroTik-based home network**, see the [network configuration and automation repository](https://github.com/Schwitzd/IaC-HomeRouter) for details. The WireGuard tunnels that connect it to the VPS are managed on the MikroTik, so the node itself does not run WireGuard.

## The node

- **Host** – `home`, Raspberry Pi 5 with 16 GB of RAM
- **OS** – [Armbian](https://www.armbian.com), Debian based
- **Kubernetes** – K3s, single node
- **Domain** – `home.schwitzd.me`

I picked **Armbian** because its kernel ships with **BTF** enabled, which Cilium 1.20 requires and the Raspberry Pi OS kernel lacks (see [raspberrypi/linux#6622](https://github.com/raspberrypi/linux/issues/6622)).

## Core technologies

- **Ansible** – Bootstraps the node: user, SSH, static IPv6, nftables and the K3s prerequisites.
- **OpenTofu** – Manages cluster resources declaratively, such as Helm releases, namespaces and secrets.
- **K3s** – Lightweight Kubernetes distribution. Its bundled networking and ingress components are disabled, and replaced by the ones below (see [K3s](#k3s)).
- **Cilium** – CNI based on eBPF, replaces kube-proxy, announces LoadBalancer IPs and enforces network policies.
- **Argo CD** – GitOps controller for the workloads, driven by the `GitOps-Home` repository.

## Cluster components
The cluster runs the following, all deployed from `GitOps-Home` except Cilium, CoreDNS and Argo CD, which are bootstrapped here:

| Layer | Components |
|---|---|
| Platform | Cilium, CoreDNS, cert-manager, trust-manager, Reloader, Traefik with the Gateway API, Argo CD, External Secrets Operator, network policies |
| Workloads | Harbor, Redis, Keycloak, Woodpecker, Home Assistant with Matter server, Mosquitto and Zigbee2MQTT |

Paperless-NGX is still planned.

Home Assistant is the hardest part: it needs mDNS on the local network inside Kubernetes. I'm following [this setup](https://community.home-assistant.io/t/running-matter-thread-with-an-external-otbr-alongside-home-assistant-on-kubernetes/1027093), which uses an external OpenThread Border Router and matches my case.

## Networking

The cluster is **dual-stack**, with IPv6 as the default, like the farm. The node sits on the server VLAN and has a static IPv6 address, while IPv4 comes from DHCP.

The Pod and Service CIDRs are defined for both address families:

| Purpose | IPv4 CIDR | IPv6 CIDR |
|---|---|---|
| Cluster Pods | `10.42.0.0/16` | `fd22:2025:6a6a:00::/56` |
| Cluster Services | `10.43.0.0/16` | `fd22:2025:6a6a:ff::/112` |

Services are exposed under `home.schwitzd.me`, delegated from the primary `schwitzd.me` zone.

## Secrets handling

Secrets live in **Infisical** (SaaS), the same as on the VPS, and reach the cluster through the External Secrets Operator. OpenBao, used on the farm, is gone together with its Azure Key Vault auto-unseal.

## Bootstrap

The user (`myhome`) is created **manually** during the Armbian installation, so there is no playbook for it. The playbooks use `sudo`, so either the user has passwordless sudo or `-K` (`--ask-become-pass`) is added to the commands.

The commands are run from the `ansible/` directory of the **control machine**. Install the needed Ansible collections first:

```sh
ansible-galaxy collection install -r requirements.yaml --force
```

The bootstrap process will:

1. Configure the static IPv6 address of the node
1. Provision and configure SSH public key authentication for the user

```sh
# Bootstrap the static IPv6 address
ansible-playbook -i inventory.yaml playbooks/bootstrap-ipv6.yaml -u myhome --ask-pass -K -e 'ansible_ssh_common_args="-o PubkeyAuthentication=no -o PreferredAuthentications=password -o IdentitiesOnly=yes"'
# Bootstrap SSH keys
ansible-playbook -i inventory.yaml playbooks/bootstrap-ssh.yaml -u myhome --ask-pass -e 'ansible_ssh_common_args="-o PubkeyAuthentication=no -o PreferredAuthentications=password -o IdentitiesOnly=yes"'
```

The node gets its IPv4 address from DHCP, as usual, and the IPv6 playbook adds a fixed IPv6 address on top of it. Armbian manages the network with `systemd-networkd`, so the playbook:

- Adds a small config file for the `end0` interface with the static IPv6 address, gateway and DNS. IPv4 is left on DHCP.
- Turns on IPv6 forwarding, which Kubernetes needs.
- Lets the node learn the Thread network routes, which Home Assistant needs, see [Home Assistant](#home-assistant).

## Host

Provision host-level configuration (SSH hardening, base packages and nftables):

```sh
ansible-playbook -i inventory.yaml playbooks/host.yaml
```

The playbook:

- **Hardens SSH**, and only allows the `myhome` user to log in.
- **Installs some basic packages** needed on the host.
- **Deploys the nftables firewall**, with a default-drop policy on input and forward. It allows SSH, ICMP, HTTPS and the Kubernetes API from the network, and the traffic of the Cilium interfaces.

## K3s

[Cilium](https://cilium.io) is the networking layer of the cluster, so it replaces Flannel, kube-proxy, the built-in network policy controller and the service load balancer (it announces the LoadBalancer IPs), and all of them are disabled in K3s. CoreDNS and Traefik are disabled too, but they are not replaced by Cilium: they are deployed through OpenTofu and GitOps so their configuration lives in git. Secrets are encrypted at rest in etcd.

The cluster is **dual-stack**, so the node, Pod and Service ranges all have an IPv6 and an IPv4 entry.

```yaml
node-ip: "<ipv6>,<ipv4>"
kubelet-arg:
  - "node-ip=<ipv6>,<ipv4>"
write-kubeconfig-mode: "644"
flannel-backend: none
disable-cloud-controller: true
disable:
  - coredns
  - servicelb
  - traefik
secrets-encryption: true
cluster-cidr: "fd22:2025:6a6a:00::/56,10.42.0.0/16"
service-cidr: "fd22:2025:6a6a:ff::/112,10.43.0.0/16"
disable-network-policy: true
disable-kube-proxy: true
tls-san:
  - "home.schwitzd.me"
```

The IPv6 family is listed first in each pair, which makes it the primary one, as on the farm.

Deploy the config before installing K3s:

```sh
ansible-playbook -i inventory.yaml playbooks/k3s.yaml --tags k3s-install-config
```

Then proceed with the installation:

```sh
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="<version>+k3s1" sh
```

The node stays `NotReady` until a CNI is installed, because Flannel is disabled. [Cilium](#cilium) is installed next.

Once K3s is installed, run the rest of the playbook, which installs `kubectl`, `helm` and the Cilium CLI, and sets up the kubeconfig:

```sh
ansible-playbook -i inventory.yaml playbooks/k3s.yaml
```

## Cluster bootstrap

Only the components the cluster cannot start without are deployed with OpenTofu, from the `terraform/` folder: the network (Cilium), the cluster DNS (CoreDNS) and Argo CD. Everything else is deployed by Argo CD from the `GitOps-Home` repository. Once Argo CD is running, these components are handed over to it too.

Initialize OpenTofu once:

```sh
cd terraform
tofu init
```

### Cilium

**Cilium** is the first component to deploy after K3s, because nothing else can run without a CNI. K3s is installed without a CNI, so the node stays `NotReady` until Cilium is up.

Cilium runs in native routing mode with kube-proxy replacement, dual-stack, and announces the LoadBalancer IPs on the network with L2 announcements, so no extra component like MetalLB is needed. The pool has two IPv4 and two IPv6 addresses, one per family for Traefik and one spare. Home Assistant and the Matter server use the host network, so they do not take an address from it.

The deployment follows the standard dual-step approach required when dealing with Kubernetes CRDs:

```sh
# Step 1: Install Cilium with CRDs
tofu apply --target=helm_release.cilium

# Step 2: Apply the IP pool and the L2 announcement policy once the CRDs are ready
tofu apply --target=kubernetes_manifest.cilium_ip
tofu apply --target=kubernetes_manifest.cilium_l2
```

> [!NOTE]
> `depends_on` is not sufficient in this case because OpenTofu resolves CRDs during the planning phase, not at apply time. This is why the manifests must be applied in a separate step after Cilium is installed.

Check that Cilium is healthy and the node is ready:

```sh
cilium status --wait
kubectl get nodes
```

The **Cilium CLI** is installed on the node by the K3s playbook, so `cilium status` and `cilium monitor` are available there.

### CoreDNS

**CoreDNS** is the DNS server for service discovery inside the cluster. K3s is installed with its packaged CoreDNS disabled, so it is deployed from the official Helm chart, which keeps its configuration in git. It must be running before Argo CD, because Argo CD needs DNS to reach GitHub.

It takes the cluster DNS addresses the kubelet is configured with: the tenth address of each Service CIDR, `fd22:2025:6a6a:ff::a` and `10.43.0.10`, with IPv6 first. External names are forwarded to the resolver of the node, the MikroTik router.

```sh
tofu apply --target=helm_release.coredns
```

### Secrets

Secrets live in **Infisical** (SaaS), in the Home project. [External Secrets Operator](https://external-secrets.io) (ESO) pulls them into the cluster, and it is deployed by Argo CD like every other application. ESO logs in to Infisical with a [machine identity](https://infisical.com/docs/documentation/platform/identities/machine-identities) using Universal Auth, and the bootstrap creates both the identity and the Kubernetes secret with its credentials, because ESO cannot fetch its own.

OpenTofu reads and creates the Infisical side with the Infisical provider. Create `terraform/private.auto.tfvars` with the **project** and **organization** IDs:

```hcl
infisical_workspace_id = "<project-id>"
infisical_org_id       = "<organization-id>"
```

Log in to the EU instance and export the session token, which the provider uses to authenticate:

```sh
infisical login --domain https://eu.infisical.com
export INFISICAL_TOKEN=$(infisical user get token --domain https://eu.infisical.com --plain --silent)
```

The bootstrap itself needs a few secrets, created by hand in the `prod` environment of the project:

| Path | Key | Used for |
|---|---|---|
| `/argocd/admin` | `password` | Admin password of Argo CD |
| `/argocd/github` | `github_repo` | URL of the `GitOps-Home` repository |
| `/argocd/github` | `github_username` | GitHub user name |
| `/argocd/github` | `github_pat` | Token Argo CD uses to read the repository |

The token is a GitHub [fine-grained personal access token](https://github.com/settings/personal-access-tokens), limited to the `GitOps-Home` repository, with the **Contents: Read-only** permission and nothing else.

Create the machine identity and the credentials secret:

```sh
tofu apply --target=kubernetes_secret_v1.auth_infisical
```

> [!NOTE]
> The credentials are written to the cluster with write-only attributes, so they are not stored twice. The client secret is still part of the OpenTofu state, which must be kept private.

### Argo CD

**Argo CD** manages everything that is not part of the bootstrap. It is installed with OpenTofu, given access to the `GitOps-Home` repository, and pointed at it with an ApplicationSet. From there on the cluster is configured by git, and the web interface is not needed during the installation.

**How Argo CD is integrated**:
- **Projects and applications**: each category of workload lives in its own Argo CD `AppProject` (`platform`, `pki`, `secrets`, `network`, `database`, `registry`, `identity`, `ci` and `home-automation`), for RBAC and resource scoping. Applications are registered declaratively as an `app.yaml` descriptor in `GitOps-Home`, pointing either at a Helm chart from an external repository with the values from the repository, or at Kustomize manifests.
- **Deployment**: applications are created by the [ApplicationSet controller](https://argo-cd.readthedocs.io/en/latest/operator-manual/applicationset/), using the [Git generator in file mode](https://argo-cd.readthedocs.io/en/latest/operator-manual/applicationset/Generators-Git/#git-generator-files) on `apps/*/app.yaml`. The ApplicationSet is defined in this infrastructure repository and bootstrapped with OpenTofu.
- **Self-management**: once the ApplicationSet is running, Argo CD manages itself like any other application.
- **Secrets**: sensitive values are never stored in git. The bootstrap provisions the only secrets needed to start, the Argo CD repository credentials and the Infisical credentials of ESO, and everything else is pulled from Infisical.
- **Clusters**: Argo CD manages the Home cluster only. The VPS is managed by Flux.

1. Install Argo CD:

    ```sh
    tofu apply --target=helm_release.argocd
    ```

1. Register the `GitOps-Home` repository. It is a Kubernetes secret with the repository credentials, so no login to the Argo CD API is needed:

    ```sh
    tofu apply --target=kubernetes_secret_v1.argocd_repository_gitops
    ```

1. Create the ApplicationSet, which scans the repository for `apps/*/app.yaml` and creates an Argo CD application for each one:

    ```sh
    tofu apply --target=kubernetes_manifest.apps_autodiscovery_home
    ```

At this point Argo CD is running and the ApplicationSet watches the `GitOps-Home` repository, which is the next step: the [GitOps hand-over](#gitops-hand-over).

> [!NOTE]
> The Argo CD web interface is not reachable until Traefik is deployed, so use `kubectl` to follow the first syncs.

> [!IMPORTANT]
> The repository credentials are write-only and are sent again only when `data_wo_revision` changes. After renewing the token in Infisical, increase the revision of `argocd_repository_gitops` and apply it again.

## GitOps hand-over

From here on the cluster is configured from the `GitOps-Home` repository. The first application that matters is **Argo CD**, which does two things:

1. **Argo CD manages itself.** It adopts the Argo CD installed by OpenTofu, with the same chart version, and keeps it from then on. The chart does not render `argocd-secret`, so the admin password and the server key of the bootstrap stay as they are.
1. **The projects are created.** It creates all the AppProject's. Until they exist

## Secrets in the cluster

The External Secrets Operator (ESO) is the first application onboarded in Argo CD with GitOps, right after Argo CD itself, because the other applications get their secrets through it. It is deployed from `apps/external-secrets` in the `secrets` namespace, with its own `secrets` project. A `ClusterSecretStore` named `infisical` connects it to the Home project in Infisical, using the `auth-infisical` credentials created by the bootstrap.

For each secret, an `ExternalSecret` tells ESO what to fetch from Infisical and which Kubernetes `Secret` to create from it:

1. Create the secret in the Home project, in a folder per app and group, for example `/cert-manager/cloudflare` with the key `api_token`.
1. Add an `ExternalSecret` next to the app in `GitOps-Home`. It references the secret by its absolute path and creates a regular Kubernetes `Secret` with the name and keys the workload expects.

## Certificates

TLS certificates are managed by **cert-manager**, deployed by Argo CD from `apps/cert-manager` in the `pki` namespace, together with trust-manager and the CA. This setup supports two scenarios:

- **Public domain certificates:** a `ClusterIssuer` named `le-clusterissuer` requests certificates for my public domain from Let's Encrypt with the [DNS-01 challenge](https://letsencrypt.org/docs/challenge-types/#dns-01-challenge) on Cloudflare, so I can securely reach the workloads of my home. The Cloudflare API token is pulled from Infisical by the External Secrets Operator.
- **Internal CA:** a private certificate authority, `home-ca`, signs the certificates for the traffic between services inside the cluster.

Argo CD installs cert-manager with its CRDs and the issuers in one sync, so no separate install step is needed.

### Public certificates

Each service has its own `Certificate` next to the Traefik gateway that uses it (`apps/traefik/certs`). cert-manager creates the Kubernetes `Secret` with the certificate, and the listener of the service on the gateway references it.

### Home CA

The CA is a chain of three resources in `apps/cert-manager`, all kept in git:

1. A `selfSigned Issuer`, used only to sign the CA certificate. Being namespaced, only certificates in that namespace can use it.
2. A `home-ca` `Certificate` (`isCA`, valid 5 years, renewed 30 days before expiry). Its key pair is the Secret `home-ca-keypair` in the `pki` namespace and never leaves it.
3. A `ClusterIssuer` named `home-ca`, which signs with that Secret.

The `selfSigned` issuer stays in place on purpose: the CA certificate needs it again when it renews. A service asks for an internal certificate with `issuerRef: home-ca`, with a `duration` of at most 45 days and a `renewBefore` of 9 days. cert-manager does not enforce the limit, so every `Certificate` has to set it.

### Trust manager

**trust-manager** hands out only the CA certificate, to the workloads that must trust it. [Read more about why this separation matters in the official trust-manager docs.](https://cert-manager.io/docs/trust/)

The `home-ca-bundle` `Bundle` copies `ca.crt` as a ConfigMap and as a Secret into the namespaces labelled `home/sync-ca: "true"` (`apps/trust-manager/namespaces.yaml`), not into every namespace.

To write a Secret, trust-manager must read Secrets, so its access is limited to the namespaces in `app.targetNamespaces` of `apps/trust-manager/values.yaml` (today only `registry`, where Harbor needs the CA). A new namespace has to be added there and get the label.

### Reloader

[**Reloader**](https://github.com/stakater/Reloader) is a small controller that watches Secrets and ConfigMaps, and does a rolling restart of the workloads that use them when they change. Kubernetes alone does not do it: it updates the files of a mounted Secret, but the application keeps what it already loaded.

That matters for the certificates. cert-manager renews them before they expire, but Redis loads its certificate only at start, so a renewed certificate has no effect until the pod restarts. Reloader does the restart.

A workload opts in with an annotation that lists the Secrets to watch, without it nothing is restarted. Redis has it on the StatefulSet, for its certificate:

```yaml
secret.reloader.stakater.com/reload: "tls-redis-server"
```

When cert-manager renews `tls-redis-server`, Reloader notices the new Secret and restarts the StatefulSet. The restart is a rolling update with an annotation on the pod template (`reloadStrategy: annotations`), so Argo CD `selfHeal` does not revert it.

Reloader watches only the namespaces in `reloader.namespaces` of `apps/reloader/values.yaml`, today only `database`. The chart creates a Role there and no ClusterRole. A new namespace has to be added to that list and to the destinations of the `platform` project.

## Gateway API with Traefik

External traffic is routed using the Kubernetes [Gateway API](https://gateway-api.sigs.k8s.io/) instead of the [traditional Traefik Ingress](https://doc.traefik.io/traefik/reference/install-configuration/providers/kubernetes/kubernetes-ingress/). **Traefik** runs as the [Gateway API controller](https://gateway-api.sigs.k8s.io/implementations/), deployed by Argo CD in the `edge-gateway` namespace, and is exposed through the LoadBalancer IPs `192.168.14.50` and `fd12:3456:789a:14::50`, provided by **Cilium**.

Traefik advertises a [GatewayClass](https://gateway-api.sigs.k8s.io/api-types/gatewayclass/), and the [Gateway](https://gateway-api.sigs.k8s.io/api-types/gateway/) `traefik-gateway` is defined in git. Each service uses a dedicated HTTPS listener and certificate, following the Gateway API model of [TLS termination per SNI](https://gateway-api.sigs.k8s.io/guides/tls/#listeners-with-different-certificates). To publish a service, add a listener to the gateway and a `Certificate` for its hostname, and an `HTTPRoute` next to the application.

The diagram below illustrates how external traffic reaches workloads in the cluster using **Cilium** for LoadBalancer IP management and **Traefik** as the Gateway controller:

```mermaid
graph LR
    Client[Client] --> VIP[(LoadBalancer IP)]

    subgraph K3s["<b>K3s Cluster</b>"]
      direction LR
      VIP --> Cilium[Cilium LB IPAM]
      Cilium --> Traefik[Traefik Gateway Controller]
      Traefik --> SVC[Kubernetes Service]
      SVC --> Pod1[App Pod 1]
      SVC --> Pod2[App Pod 2]

      GatewayAPI[Gateway API objects] -. config .-> Traefik
    end
```

> [!NOTE]
> Cilium translates the LoadBalancer address in eBPF, so the node firewall sees the traffic with the address of the pod. The nftables ruleset therefore allows HTTPS from the network to the pods.

## Home Automation

The smart home services run together in the `home-automation` namespace. The Matter and Thread setup follows [this post](https://community.home-assistant.io/t/running-matter-thread-with-an-external-otbr-alongside-home-assistant-on-kubernetes/1027093), with an external OpenThread Border Router (OTBR): a separate device on the network, not a dongle on the node.

```mermaid
flowchart LR
    HA["Home Assistant"]
    Matter["Matter server<br/>(Thread and Matter devices)"]
    MQTT["Mosquitto"]
    Z2M["Zigbee2MQTT<br/>(Zigbee devices)"]
    OTBR["OTBR<br/>(Thread border router)"]

    HA <-->|"WebSocket 5580"| Matter
    HA -->|"REST 8080"| OTBR
    Matter -->|"Matter UDP 5540,<br/>REST 8080"| OTBR
    HA <-->|"MQTT"| MQTT
    Z2M <-->|"MQTT"| MQTT
```

- **Home Assistant:** the hub. It controls the Thread and Matter devices through the Matter server, and the Zigbee devices through the MQTT broker.
- **Matter server:** the Matter controller. It adds the devices and sends them commands, and reaches the Thread ones through the OTBR.
- **OTBR:** connects the Thread network to the IP network. It sits in the IoT VLAN, outside the cluster. Home Assistant also reads its REST API to show the Thread network and to pass the credentials to the Matter server. This link is optional, the Thread devices work without it.
- **Mosquitto:** the MQTT **broker**. It passes the messages on and checks the login, which all clients share.
- **Zigbee2MQTT:** an MQTT **client**. It publishes the Zigbee devices to the broker and sends back the commands it receives. Home Assistant is a client too, so the two only meet through the broker.

### Requirements

These requirements affect the host and the cluster:

- **Host network**: Home Assistant and the [matter.js server](https://github.com/matter-js/matterjs-server) run with `hostNetwork: true` and `dnsPolicy: ClusterFirstWithHostNet`, because mDNS multicast does not cross Cilium's overlay. Cilium network policies do not apply to these pods, so the node firewall is what protects them.
- **Namespace**: It needs the `pod-security.kubernetes.io/enforce: privileged` label, otherwise the `hostNetwork` pods are rejected.
- **Thread routes**: The Thread devices are on their own IPv6 network, and the OTBR tells the node how to reach it through its IPv6 Router Advertisements. The node ignores these routes by default, so the IPv6 bootstrap turns them on in `systemd-networkd`. The default route and the addresses stay static.
- **Firewall.** The nftables ruleset allows mDNS (UDP `5353`) and Matter (UDP `5540`) from the network, as the pods share the node's network.
- **Same network segment.** mDNS does not cross VLANs, so the OTBR and the Matter devices must be in the same segment as the node, or the MikroTik needs an mDNS repeater and the matching firewall rules.

## To Do

- Implement ClusterTrustBundle
