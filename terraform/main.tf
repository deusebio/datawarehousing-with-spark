# Copyright 2024 Canonical Ltd.
# See LICENSE file for licensing details.

#############################
# Object Storage
#############################

module azure_storage {
  count = var.storage_backend == "azure_storage" ? 1 : 0
  source = "./azure"
  AZURE_REGION = var.azure_storage.region
  AZURE_RESOURCE_GROUP = var.azure_storage.resource_group
  AZURE_STORAGE_ACCOUNT = var.azure_storage.storage_account

  providers = {
    azurerm = azurerm
  }
}

#############################
# Observability Stack
#############################

resource "juju_model" "cos" {
  lifecycle {
    replace_triggered_by = []
  }

  name = "cos"

  credential = var.K8S_CREDENTIAL

  cloud {
    name = var.K8S_CLOUD
  }

  config = {
    logging-config              = "<root>=INFO"
    update-status-hook-interval = "5m"
    juju-http-proxy = var.http_proxy
    juju-https-proxy = var.https_proxy
    juju-no-proxy = var.no_proxy
  }
}

module "cos" {
  depends_on = [juju_model.cos]
  source       = "git::https://github.com/canonical/observability-stack//terraform/cos-lite?ref=7448dadb996835c1c0ae1d79d2f435992652d410"
  model_uuid   = juju_model.cos.uuid
  internal_tls = false
}


#############################
# Spark
#############################

resource "juju_model" "spark" {
  lifecycle {
    replace_triggered_by = []
  }

  # depends_on=[juju_model.kafka]

  name = "spark"

  credential = var.K8S_CREDENTIAL

  cloud {
    name = var.K8S_CLOUD
  }

  config = {
    logging-config              = "<root>=INFO"
    update-status-hook-interval = "5m"
    juju-http-proxy = var.http_proxy
    juju-https-proxy = var.https_proxy
    juju-no-proxy = var.no_proxy

  }
}

resource "juju_model" "istio" {
  lifecycle {
    replace_triggered_by = []
  }

  # depends_on=[juju_model.kafka]

  name = "istio-system"

  credential = var.K8S_CREDENTIAL

  cloud {
    name = var.K8S_CLOUD
  }

  config = {
    logging-config              = "<root>=INFO"
    update-status-hook-interval = "5m"
    juju-http-proxy = var.http_proxy
    juju-https-proxy = var.https_proxy
    juju-no-proxy = var.no_proxy

  }
}


module "spark" {
  depends_on = [module.cos, juju_model.spark]

  source                	  = "git::https://github.com/canonical/spark-k8s-bundle//terraform/products/charmed-spark?ref=wip-improvements"
  model_uuid                = juju_model.spark.uuid
  create_model              = false

  spark_risk = "edge"

  storage_backend           = var.storage_backend
  
  s3_access_key             = var.storage_backend == "s3" ? var.s3.access_key : null
  s3_secret_key             = var.storage_backend == "s3" ? var.s3.secret_key : null
  s3_config                 = var.storage_backend == "s3" ? {
    bucket               = var.s3.bucket
    endpoint             = var.s3.endpoint
    region               = var.s3.region
    path                 = var.s3.path
  } : {}
  
  azure_storage_secret_key      = var.storage_backend == "azure_storage" ? module.azure_storage[0].secret_key : null

  azure_storage_config          = var.storage_backend == "azure_storage" ? {
    container       = module.azure_storage[0].container_name
    storage-account = module.azure_storage[0].storage_account
    resource-group  = module.azure_storage[0].resource_group
    protocol        = "abfss"
    path            = "spark-events"
  } : {}

  service_mesh_mode = "managed"
  istio_system_model_uuid = juju_model.istio.uuid

  cos_offers = {
    dashboard=module.cos.offers.grafana_dashboards.url
    metrics=module.cos.offers.prometheus_receive_remote_write.url,
    logging=module.cos.offers.loki_logging.url
  }
}

#############################
# Kafka
#############################

resource "juju_model" "kafka" {
  lifecycle {
    replace_triggered_by = []
  }

  depends_on=[juju_model.cos]

  name = "kafka"

  credential = var.K8S_CREDENTIAL

  cloud {
    name = var.K8S_CLOUD
  }

  config = {
    logging-config              = "<root>=INFO"
    update-status-hook-interval = "5m"
    # juju-http-proxy = var.http_proxy
    # juju-https-proxy = var.https_proxy
    # juju-no-proxy = var.no_proxy
  }
}

locals {
  dashboard = module.cos.offers.grafana_dashboards.url == null ? "placeholder" : module.cos.offers.grafana_dashboards.url
}

module "kafka" {
  depends_on = [module.cos, juju_model.kafka]

  source                	  = "git::https://github.com/deusebio/kafka-k8s-bundle//terraform?ref=wip-improvements"

  model_uuid = juju_model.kafka.uuid

  ui = {
    units = 0
  }

  connect = {
    units = 0
  }

  karapace = {
    units = 0
  }

  cos_offers = {
    dashboard = local.dashboard
    metrics   = module.cos.offers.prometheus_receive_remote_write.url
    logging   = module.cos.offers.loki_logging.url
  }
}

resource "juju_application" "producer" {
  name = "producer"

  model_uuid  = juju_model.kafka.uuid

  charm {
    name    = "kafka-test-app"
    channel = "latest/edge/fix-client-interpreter"
    base    = "ubuntu@24.04"
  }

  units = 1

  config = {
    num_messages = 80000
    role = "producer"
    topic_name = "test-topic"
  }
}


resource "juju_application" "spark_streaming" {
  name = "spark-streaming"

  model_uuid      = juju_model.kafka.uuid

  charm {
    name    = "spark-test-app"
    channel = "latest/edge/fix-client-interpreter"
    revision = 8
  }

  resources = {
    spark-image = "ghcr.io/canonical/charmed-spark@sha256:60cf63a8ac9e45c7afd9babe217f3f49ba06907584ebca99e796d53ee12743e5"
  }

  config = {
    namespace = juju_model.kafka.name
    flavour = "kafka"
    partitions = 10
    spark-image = "ghcr.io/canonical/charmed-spark@sha256:60cf63a8ac9e45c7afd9babe217f3f49ba06907584ebca99e796d53ee12743e5"
  }

  units = 1

  trust = true

  constraints = "arch=amd64"
}


resource "juju_integration" "spark_streaming_hub" {

  depends_on = [module.spark,juju_application.spark_streaming]
  model_uuid = juju_model.kafka.uuid

  application {
    name = juju_application.spark_streaming.name
    endpoint = "spark-service-account"
  }

  application {
    offer_url = module.spark.offers.integration_hub_service_account.url
  }

}

resource "juju_integration" "spark_streaming_metastore" {

  depends_on = [module.spark,juju_application.spark_streaming]
  model_uuid = juju_model.kafka.uuid

  application {
    name = juju_application.spark_streaming.name
    endpoint = "metastore"
  }

  application {
    offer_url = module.spark.offers.metastore.url
  }

}

resource "juju_integration" "spark_streaming_kafka" {

  depends_on = [module.kafka, juju_application.spark_streaming]
  model_uuid = juju_model.kafka.uuid

  application {
    name = juju_application.spark_streaming.name
    endpoint = "kafka"
  }

  application {
    name = module.kafka.app_names.broker
    endpoint = "kafka-client"
  }

}

 
############################
# Kubeflow
############################

resource "juju_model" "kubeflow" {
  count = var.enable_kubeflow ? 1 : 0

  lifecycle {
    replace_triggered_by = []
  }

  depends_on=[juju_model.spark]

  name = "kubeflow"

  credential = var.K8S_CREDENTIAL

  cloud {
    name = var.K8S_CLOUD
  }

  config = {
    logging-config              = "<root>=INFO"
    update-status-hook-interval = "5m"
    juju-http-proxy = var.http_proxy
    juju-https-proxy = var.https_proxy
    juju-no-proxy = var.no_proxy
  }
}


module "kubeflow" {
  count = var.enable_kubeflow ? 1 : 0

  source                	  = "git::https://github.com/canonical/charmed-kubeflow-solutions//terraform/products/kubeflow?ref=wip-refactor-istio"

  release            = "latest"
  risk               = "edge"
  create_model       = false
  model_uuid         = juju_model.kubeflow[0].uuid
  
  auth_type          = "dex"

  dex_auth_config = {
    static-password = "admin"
    static-username = "admin"
  }

  s3_bucket_global = "kfp"
  s3_access_key_global = var.s3.access_key
  s3_secret_key_global = var.s3.secret_key
  s3_endpoint_global = var.s3.endpoint

  mlmd_storage_size = "10GB"
  mysql_storage_size = "1GB"
  minio_storage_size = "1GB"

  enable_kfp         = true
  enable_katib       = false
  enable_notebooks   = true
  enable_tensorboard = false
  enable_training_v1 = false
  enable_training_v2 = false
  enable_mlflow      = false
  enable_kserve      = false
  enable_feast       = false
  enable_spark       = false

  # Observability is always enabled in kubeflow-cos and automatically wired to COS
  enable_observability = true
  dashboards_offer     = module.cos.offers.grafana_dashboards.url
  logging_offer        = module.cos.offers.loki_logging.url
  metrics_offer        = module.cos.offers.prometheus_receive_remote_write.url

  external_integrations = {
    default = {
      profile = "*"
      mysql = null
      postgresql = null
      spark = {
        kind = "offer"
        url = module.spark.offers.integration_hub_service_account.url
        service_account = "spark-user"
      }
    }
  }
}

############################
# Airflow
############################

resource "juju_model" "airflow" {
  count = var.enable_airflow ? 1 : 0

  lifecycle {
    replace_triggered_by = []
  }

  name = "airflow"

  credential = var.K8S_CREDENTIAL

  cloud {
    name = var.K8S_CLOUD
  }

  config = {
    logging-config              = "<root>=INFO"
    update-status-hook-interval = "5m"
    # juju-http-proxy = var.http_proxy
    # juju-https-proxy = var.https_proxy
    # juju-no-proxy = var.no_proxy
  }
}


resource "juju_offer" "airflow_ingress" {
  count = var.enable_airflow ? 1 : 0

  name             = "airflow-ingress"
  model_uuid       = juju_model.cos.uuid
  application_name = module.cos.components.traefik.application.name
  endpoints        = [module.cos.components.traefik.provides.ingress]
}

module "airflow" {
  count = var.enable_airflow ? 1 : 0

  source = "./airflow"

  model_uuid = juju_model.airflow[0].uuid

  worker_namespace      = var.airflow_worker_namespace
  traefik_ingress_offer = juju_offer.airflow_ingress[0].url
  spark_service_account = module.spark.offers.integration_hub_service_account.url
}
