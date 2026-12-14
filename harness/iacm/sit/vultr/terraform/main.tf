variable "cluster_label" {
  type = string
}

variable "region" {
  type = string
}

variable "kubernetes_version" {
  type = string
}

variable "node_plan" {
  type = string
}

variable "node_quantity" {
  type = number
  validation {
    condition     = var.node_quantity >= 2
    error_message = "Use at least two nodes for this canary demonstration."
  }
}

resource "vultr_kubernetes" "service_cluster" {
  label           = var.cluster_label
  region          = var.region
  version         = var.kubernetes_version
  enable_firewall = true

  node_pools {
    label         = "service-workers"
    plan          = var.node_plan
    node_quantity = var.node_quantity
  }
}

output "cluster_id" {
  value = vultr_kubernetes.service_cluster.id
}

output "kubeconfig_base64" {
  value     = vultr_kubernetes.service_cluster.kube_config
  sensitive = true
}
