variable "state_passphrase" {}

terraform {
  required_providers {
    google = {
      source = "hashicorp/google"
      version = "8.12.0"
    }
    tls = {
      source = "hashicorp/tls"
      version = "4.4.2"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "5.30.0"
    }
    sops = {
      source  = "carlpett/sops"
      version = "1.4.1"
    }
  }

  encryption {
    key_provider "pbkdf2" "encrypt" {
      passphrase = var.state_passphrase
    }

    method "aes_gcm" "encrypt" {
      keys = key_provider.pbkdf2.encrypt
    }

    state {
      method = method.aes_gcm.encrypt
      enforced = true
    }

    plan {
      method = method.aes_gcm.encrypt
      enforced = true
    }
  }
}

data "sops_file" "cluster_sops" {
  source_file = "secrets/cluster_sops.sops.txt"
  input_type = "raw"
}
data "sops_file" "cloudflare_token" {
  source_file = "secrets/cloudflare_token.sops.txt"
  input_type = "raw"
}
data "sops_file" "gcloud_account" {
  source_file = "secrets/gcloud_account.sops.json"
  input_type = "json"
}   

locals {
  gcloud_external_ip = google_compute_instance.prod_vm.network_interface.0.access_config.0.nat_ip
  gcloud_ip = google_compute_instance.prod_vm.network_interface.0.network_ip
  kube_port = 21562
  k3s_init_script = templatefile("./k3s-init.yaml", { age_key = data.sops_file.cluster_sops.raw })
  gcloud_connection = {
    host = local.gcloud_external_ip
    user = "crnpay"
    private_key = trimspace(tls_private_key.ssh_key.private_key_pem)
  }
}

provider "google" {
  credentials = data.sops_file.gcloud_account.raw
  project = "crnpay"
  region = "europe-north1"
  zone = "europe-north1-a"
}

provider "cloudflare" {
  api_token = data.sops_file.cloudflare_token.raw
}

resource "tls_private_key" "ssh_key" {
  algorithm = "ED25519"
}

resource "google_compute_instance" "prod_vm" {
  name = "crnpay-prod"
  machine_type = "e2-medium"
  tags = ["https-server", "k8s-control-plane"]

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-13"
    }
  }

  network_interface {
    network = "default"

    access_config { }
  }

  metadata = {
    ssh-keys = "crnpay:${trimspace(tls_private_key.ssh_key.public_key_openssh)}"
  }
}

resource "null_resource" "k3s_init_script" {
  depends_on = [ google_compute_instance.prod_vm ]

  connection {
    host = local.gcloud_external_ip
    user = "crnpay"
    private_key = trimspace(tls_private_key.ssh_key.private_key_pem)
  }

  provisioner "file" {
    content = local.k3s_init_script
    destination = "/tmp/flux.yaml"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo install -D -m 600 /tmp/flux.yaml /var/lib/rancher/k3s/server/manifests/flux.yaml",
      "rm /tmp/flux.yaml",
    ]
  }
}

resource "google_compute_firewall" "allow-kube" {
  name = "allow-kube"
  network = "default"

  allow {
    protocol = "tcp"
    ports = [local.kube_port]
  }

  target_tags = ["k8s-control-plane"]
  source_ranges = ["0.0.0.0/0"]
}

resource "google_compute_firewall" "allow-https" {
  name = "allow-https"
  network = "default"

  allow {
    protocol = "tcp"
    ports = [443]
  }

  target_tags = ["https-server"]
  source_ranges = ["0.0.0.0/0"]
}

data "cloudflare_zone" "crnpay" {
  filter = {
    name = "sagisolas.site"
  }
}

resource "cloudflare_dns_record" "crnpay-prod" {
  name = "crnpay.sagisolas.site"
  zone_id = data.cloudflare_zone.crnpay.id
  type = "A"
  ttl = 1
  proxied = false
  content = local.gcloud_external_ip
}

resource "cloudflare_dns_record" "crnpay-wildcard-prod" {
  name = "*.crnpay.sagisolas.site"
  zone_id = data.cloudflare_zone.crnpay.id
  type = "A"
  ttl = 1
  proxied = false
  content = local.gcloud_external_ip
}

module "k3s" {
  source = "registry.terraform.io/xunleii/k3s/module"
  version = "3.4.0"

  depends_on_ = null_resource.k3s_init_script
  k3s_version = "v1.35.11+k3s1"
  cluster_domain = "cluster.local"
  use_sudo = true

  servers = {
    "crnpay-prod" = {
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

output "kube_config" {
  value = replace(module.k3s.kube_config, ":6443", ":${local.kube_port}") # k3s hardcodes kube api port
  sensitive = true
}
output "ssh_private_key" {
  value = tls_private_key.ssh_key.private_key_openssh
  sensitive = true
}
