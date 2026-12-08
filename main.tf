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
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "3.6.0"
    }
    age = {
      source  = "clementblaise/age"
      version = "0.1.1"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }
  }

  encryption {
    key_provider "pbkdf2" "encrypt" {
      passphrase = var.password
    }

    method "aes_gcm" "encrypt" {
      keys = key_provider.pbkdf2.encrypt
    }

    state {
      method = method.aes_gcm.encrypt
    }
  }
}

provider "google" {
  project = "project-f4b3df70-4b95-4a44-a6e"
  region = "europe-north1"
  zone = "europe-north1-a"
}

locals {
  gcloud_external_ip = google_compute_instance.prod_vm.network_interface.0.access_config.0.nat_ip
  gcloud_ip = google_compute_instance.prod_vm.network_interface.0.network_ip
  kube_port = 21562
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

