output "kube_config" {
  value = replace(module.k3s.kube_config, ":6443", ":${local.kube_port}") # k3s hardcodes kube api port
  sensitive = true
}

output "ssh_private_key" {
  value = tls_private_key.ssh_key.private_key_openssh
  sensitive = true
}

output "sops_age_public_key" {
  value = age_secret_key.sops-prod.public_key
}

output "sops_age_secret_key" {
  value = age_secret_key.sops-prod.secret_key
  sensitive = true
}