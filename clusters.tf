module "k3s" {
  source = "registry.terraform.io/xunleii/k3s/module"
  version = "3.4.0"

  depends_on_ = google_compute_instance.prod_vm
  k3s_version = "v1.35.11+k3s1"
  cluster_domain = "cluster.local"
  use_sudo = true

  servers = {
    gcloud = {
      ip = local.gcloud_ip
      connection = {
        host = local.gcloud_external_ip
        user = "crnpay"
        private_key = trimspace(tls_private_key.ssh_key.private_key_pem)
      }
      flags = [ 
        "--tls-san ${local.gcloud_external_ip}",
        "--tls-san ${cloudflare_dns_record.crnpay-prod.name}",
        "--https-listen-port ${local.kube_port}"
      ]
    }
  }
}

provider "kubernetes" {
  host = "https://${local.gcloud_external_ip}:${local.kube_port}"
  client_certificate = module.k3s.kubernetes.client_certificate
  client_key = module.k3s.kubernetes.client_key
  cluster_ca_certificate = module.k3s.kubernetes.cluster_ca_certificate
}

provider "helm" {
  kubernetes = {
    host = "https://${local.gcloud_external_ip}:${local.kube_port}"
    client_certificate = module.k3s.kubernetes.client_certificate
    client_key = module.k3s.kubernetes.client_key
    cluster_ca_certificate = module.k3s.kubernetes.cluster_ca_certificate
  }
}

resource "kubernetes_namespace_v1" "flux-system" {
  metadata {
    name = "flux-system"
  }
  lifecycle {
    ignore_changes = [metadata[0].labels, metadata[0].annotations]
  }
}

resource "age_secret_key" "sops-prod" {}

resource "kubernetes_secret_v1" "sops-age" {
  metadata {
    name = "sops-age"
    namespace = kubernetes_namespace_v1.flux-system.metadata[0].name
  }
  data = {
    "age.agekey" = age_secret_key.sops-prod.secret_key
  }
}

resource "kubernetes_secret_v1" "domains" {
  metadata {
    name = "domains"
    namespace = kubernetes_namespace_v1.flux-system.metadata[0].name
  }
  data = {
    domain = "crnpay.sagisolas.site"
    instances_domain = "\"*.crnpay.sagisolas.site\""
  }
}

resource "helm_release" "flux-operator" {
  name = "flux-operator"
  repository = "oci://ghcr.io/controlplaneio-fluxcd/charts/"
  chart = "flux-operator"
  namespace = kubernetes_namespace_v1.flux-system.metadata[0].name
  version = "0.64.1"
}

resource "helm_release" "flux-instance" {
  depends_on = [helm_release.flux-operator]

  name = "flux-instance"
  repository = "oci://ghcr.io/controlplaneio-fluxcd/charts/"
  chart = "flux-instance"
  namespace = kubernetes_namespace_v1.flux-system.metadata[0].name
  version = "0.64.1"
  values = [
    yamlencode({
      instance = {
        distribution = {
          version = "2.10.1"
          registry = "ghcr.io/fluxcd"
        }
        cluster = {
          type = "kubernetes"
          size = "small"
        }
        components = [
          "helm-controller",
          "kustomize-controller",
          "source-controller",
          "source-watcher",
        ]
        sync = {
          kind = "GitRepository"
          interval = "30m"
          url = "https://github.com/sagisolas/crnpay-saas-infra"
          ref: "refs/heads/main"
          path: "clusters/prod"
        }
      }
    })
  ]
}
