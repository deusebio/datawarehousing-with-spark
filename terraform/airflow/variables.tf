variable "model_uuid" {
  description = "UUID of the Juju model to deploy into."
  type        = string
}

variable "worker_namespace" {
  description = "Kubernetes namespace to create for Airflow worker pods, separate from the Spark namespace."
  type        = string
  default     = "airflow-worker-namespace"
  nullable    = false

  validation {
    condition     = length(var.worker_namespace) <= 63 && can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.worker_namespace))
    error_message = "The worker namespace must be a DNS label of 1-63 lowercase letters, digits or hyphens, starting and ending with a letter or digit."
  }
}

variable "traefik_ingress_offer" {
  description = "Offer URL for Traefik's ingress endpoint."
  type        = string
  nullable    = false
}

variable "spark_service_account" {
  description = "Offer URL for the Spark integration hub's service account endpoint."
  type        = string
  nullable    = false
}