variable "state_passphrase" {}

terraform {
  required_providers {
    hcloud = {
      source  = "hetznercloud/hcloud"
      version = "~> 1.45"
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
data "sops_file" "hcloud_token" {
  source_file = "secrets/hcloud_token.sops.txt"
  input_type = "raw"
}

locals {
  hcloud_external_ip = hcloud_server.staging_vm.ipv4_address
  kube_port = 21562
  k3s_init_script = templatefile("./k3s-init.yaml", { age_key = data.sops_file.cluster_sops.raw })
  gcloud_connection = {
    host = local.hcloud_external_ip
    user = "root"
    private_key = trimspace(tls_private_key.ssh_key.private_key_pem)
  }
}

provider "hcloud" {
  token = data.sops_file.hcloud_token.raw
}

provider "cloudflare" {
  api_token = data.sops_file.cloudflare_token.raw
}

resource "tls_private_key" "ssh_key" {
  algorithm = "ED25519"
}

resource "hcloud_ssh_key" "main" {
  name = "crnpay"
  public_key = tls_private_key.ssh_key.public_key_openssh
}

# import {
#   id = "178899019"
#   to = hcloud_server.staging_vm
# }

resource "hcloud_server" "staging_vm" {
  name = "crnpay-staging"
  server_type = "cpx22"
  image = "debian-13"
  ssh_keys = [ hcloud_ssh_key.main.id ]
}

resource "null_resource" "k3s_init_script" {
  depends_on = [ hcloud_server.staging_vm ]

  connection {
    host = local.hcloud_external_ip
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

data "cloudflare_zone" "crnpay" {
  filter = {
    name = "sagisolas.site"
  }
}

resource "cloudflare_dns_record" "crnpay_staging" {
  name = "staging.crnpay.sagisolas.site"
  zone_id = data.cloudflare_zone.crnpay.id
  type = "A"
  ttl = 1
  proxied = false
  content = local.hcloud_external_ip
}

resource "cloudflare_dns_record" "crnpay_wildcard_staging" {
  name = "*.staging.crnpay.sagisolas.site"
  zone_id = data.cloudflare_zone.crnpay.id
  type = "A"
  ttl = 1
  proxied = false
  content = local.hcloud_external_ip
}

module "k3s" {
  source = "registry.terraform.io/xunleii/k3s/module"
  version = "3.4.0"

  depends_on_ = null_resource.k3s_init_script
  k3s_version = "v1.35.11+k3s1"
  cluster_domain = "cluster.local"

  servers = {
    "crnpay-staging" = {
      ip = local.hcloud_external_ip
      connection = {
        host = local.hcloud_external_ip
        private_key = trimspace(tls_private_key.ssh_key.private_key_pem)
      }
      flags = [ 
        "--tls-san ${local.hcloud_external_ip}",
        "--tls-san ${cloudflare_dns_record.crnpay_staging.name}",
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
