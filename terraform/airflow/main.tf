resource "kubernetes_namespace_v1" "worker" {
  metadata {
    name = var.worker_namespace
  }
}

resource "random_bytes" "fernet_key" {
  length = 32
}

resource "juju_secret" "fernet_key" {
  model_uuid = var.model_uuid
  name       = "airflow-fernet-key"
  value = {
    fernet-key = replace(replace(random_bytes.fernet_key.base64, "+", "-"), "/", "_")
  }
}

module "charmed_airflow" {
  source     = "git::https://github.com/deusebio/charmed-airflow-solutions//modules/charmed-airflow?ref=wip-improvements"
  model_uuid = var.model_uuid

  executor = "kubernetes"

  airflow_api_server = {
    revision = 16
  }

  airflow_coordinator = {
    config = {
      fernet_key_secret = "secret:${juju_secret.fernet_key.secret_id}"
    }
  }

  airflow_kubernetes_executor = {
    config = {
      namespace  = kubernetes_namespace_v1.worker.metadata[0].name
      base_image = "ghcr.io/canonical/airflow-spark:3.1.8"
    }
  }
}

resource "juju_access_secret" "fernet_key" {
  model_uuid   = var.model_uuid
  secret_id    = juju_secret.fernet_key.secret_id
  applications = [module.charmed_airflow.applications.airflow.coordinator.application.name]
}

# ---------------------------------------------------------------------------
# git-integrator — distributes the workshop repo as an Airflow DAG bundle.
# Airflow picks up any *.py files under the configured path as DAGs.
# ---------------------------------------------------------------------------
module "git_integrator" {
  source     = "git::https://github.com/canonical/git-integrator//terraform?ref=git-integrator-rev5"
  model_uuid = var.model_uuid
  channel    = "1.0/edge"
  config = {
    repository_url = "https://github.com/canonical/workflows-team-workshops"
    tracking_ref   = "main"
    path           = "./airflow/airflow-spark/dags/"
  }
}

# Relate git-integrator to the Airflow coordinator so the coordinator creates
# a GitDagBundle pointing at the workshop repo.
resource "juju_integration" "coordinator_git" {
  model_uuid = var.model_uuid
  application {
    name     = module.charmed_airflow.applications.airflow.coordinator.application.name
    endpoint = "git"
  }
  application {
    name     = module.git_integrator.application.name
    endpoint = module.git_integrator.provides.git
  }
}

resource "juju_integration" "coordinator_spark_hub" {
  model_uuid = var.model_uuid

  application {
    name     = module.charmed_airflow.applications.airflow.coordinator.application.name
    endpoint = "spark-service-account"
  }

  application {
    offer_url = var.spark_service_account
  }
}

resource "juju_integration" "api_server_ingress" {
  model_uuid = var.model_uuid

  application {
    name     = module.charmed_airflow.applications.airflow.api_server.application.name
    endpoint = "ingress"
  }

  application {
    offer_url = var.traefik_ingress_offer
  }
}