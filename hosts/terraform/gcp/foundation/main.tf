# Google Cloud Architecture Framework foundation: two folders, two projects, four baseline
# organisation policies, a monthly budget that publishes to a Pub/Sub topic, and a keyless
# Workload Identity Federation pool for the agents.

# ---- Folders and projects ----------------------------------------------------------------

resource "google_folder" "infra" {
  display_name = var.folder_name_infra
  parent       = "organizations/${var.org_id}"
}

resource "google_folder" "ai_foundry" {
  display_name = var.folder_name_ai_foundry
  parent       = "organizations/${var.org_id}"
}

resource "google_project" "infra" {
  name                = "${var.project_id_prefix}-infra"
  project_id          = "${var.project_id_prefix}-infra"
  folder_id           = google_folder.infra.name
  billing_account     = var.billing_account_id
  auto_create_network = false
  labels = {
    workload = "infra"
  }
}

resource "google_project" "ai_foundry" {
  name                = "${var.project_id_prefix}-ai-foundry"
  project_id          = "${var.project_id_prefix}-ai-foundry"
  folder_id           = google_folder.ai_foundry.name
  billing_account     = var.billing_account_id
  auto_create_network = false
  labels = {
    workload = "ai-foundry"
  }
}

resource "google_project_service" "infra" {
  for_each = var.infra_project_services

  project            = google_project.infra.project_id
  service            = each.value
  disable_on_destroy = false
}

# ---- Four baseline organisation policies -------------------------------------------------

# No service account key can be made, so no long-lived JSON key exists to leak.
resource "google_org_policy_policy" "disable_service_account_key_creation" {
  name   = "organizations/${var.org_id}/policies/iam.disableServiceAccountKeyCreation"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      enforce = "TRUE"
    }
  }
}

# Resources can only be made in the allowed locations.
resource "google_org_policy_policy" "resource_locations" {
  name   = "organizations/${var.org_id}/policies/gcp.resourceLocations"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      values {
        allowed_values = var.allowed_regions
      }
    }
  }
}

# Every new bucket uses uniform bucket-level access (no per-object ACLs).
resource "google_org_policy_policy" "uniform_bucket_level_access" {
  name   = "organizations/${var.org_id}/policies/storage.uniformBucketLevelAccess"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      enforce = "TRUE"
    }
  }
}

# No VM gets an external IP address unless a narrower policy on a project allows it.
resource "google_org_policy_policy" "vm_external_ip_access" {
  name   = "organizations/${var.org_id}/policies/compute.vmExternalIpAccess"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      deny_all = "TRUE"
    }
  }
}

# ---- Budget and alert Pub/Sub topic (notifications only; does not stop spend alone) ------

resource "google_pubsub_topic" "budget_alerts" {
  project = google_project.infra.project_id
  name    = var.budget_topic_name

  message_storage_policy {
    allowed_persistence_regions = [var.primary_region]
  }

  depends_on = [google_project_service.infra]
}

resource "google_billing_budget" "monthly" {
  billing_account = var.billing_account_id
  display_name    = "monthly-budget-${var.monthly_budget_usd}-usd"

  budget_filter {
    projects = [
      "projects/${google_project.infra.number}",
      "projects/${google_project.ai_foundry.number}",
    ]
    calendar_period = "MONTH"
  }

  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(var.monthly_budget_usd)
    }
  }

  dynamic "threshold_rules" {
    for_each = var.budget_thresholds

    content {
      threshold_percent = threshold_rules.value
      spend_basis       = "CURRENT_SPEND"
    }
  }

  all_updates_rule {
    pubsub_topic   = google_pubsub_topic.budget_alerts.id
    schema_version = "1.0"
  }
}

# ---- Keyless sign-in: Workload Identity Federation ---------------------------------------

resource "google_iam_workload_identity_pool" "agents" {
  project                   = google_project.infra.project_id
  workload_identity_pool_id = var.workload_identity_pool_id
  display_name              = var.workload_identity_pool_id
  description               = "Keyless sign-in for the agents; no service account key exists."

  depends_on = [google_project_service.infra]
}

resource "google_iam_workload_identity_pool_provider" "agents_oidc" {
  project                            = google_project.infra.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.agents.workload_identity_pool_id
  workload_identity_pool_provider_id = var.workload_identity_provider_id
  display_name                       = var.workload_identity_provider_id

  attribute_mapping = {
    "google.subject" = "assertion.sub"
  }
  attribute_condition = "assertion.sub == \"${var.oidc_allowed_subject}\""

  oidc {
    issuer_uri = var.oidc_issuer_uri
  }
}

# The identity the OIDC subject becomes. It holds no role here; grant it only what a task needs.
resource "google_service_account" "agent" {
  project      = google_project.infra.project_id
  account_id   = var.agent_service_account_id
  display_name = var.agent_service_account_id

  depends_on = [google_project_service.infra]
}

resource "google_service_account_iam_member" "agent_workload_identity_user" {
  service_account_id = google_service_account.agent.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.agents.name}/subject/${var.oidc_allowed_subject}"
}

# ---- Opt-in credit-pool budget guard & keyless kill-switch subscription ------------------

resource "google_billing_budget" "credit_pool" {
  count           = var.enable_budget_kill_switch ? 1 : 0
  billing_account = var.billing_account_id
  display_name    = "credit-pool-budget-${var.credit_pool_budget_usd}-usd"

  budget_filter {
    projects = [
      "projects/${google_project.infra.number}",
      "projects/${google_project.ai_foundry.number}",
    ]
    calendar_period = "YEAR"
  }

  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(var.credit_pool_budget_usd)
    }
  }

  dynamic "threshold_rules" {
    for_each = var.budget_thresholds

    content {
      threshold_percent = threshold_rules.value
      spend_basis       = "CURRENT_SPEND"
    }
  }

  all_updates_rule {
    pubsub_topic   = google_pubsub_topic.budget_alerts.id
    schema_version = "1.0"
  }
}

resource "google_service_account" "budget_kill_switch" {
  count        = var.enable_budget_kill_switch ? 1 : 0
  project      = google_project.infra.project_id
  account_id   = "budget-kill-switch"
  display_name = "Keyless budget kill-switch subscriber"

  depends_on = [google_project_service.infra]
}

resource "google_pubsub_subscription" "budget_kill_switch" {
  count   = var.enable_budget_kill_switch ? 1 : 0
  project = google_project.infra.project_id
  name    = "${var.budget_topic_name}-kill-switch"
  topic   = google_pubsub_topic.budget_alerts.id

  ack_deadline_seconds       = 20
  message_retention_duration = "86400s"
  retain_acked_messages      = false
}

resource "google_pubsub_subscription_iam_member" "budget_kill_switch_subscriber" {
  count        = var.enable_budget_kill_switch ? 1 : 0
  project      = google_project.infra.project_id
  subscription = google_pubsub_subscription.budget_kill_switch[0].name
  role         = "roles/pubsub.subscriber"
  member       = "serviceAccount:${google_service_account.budget_kill_switch[0].email}"
}
