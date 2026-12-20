# Google Cloud Architecture Framework foundation: two folders, three projects (infra, AI foundry and
# Kubernetes), eight baseline organisation policies (one opt-in), a monthly budget that publishes to a
# Pub/Sub topic, opt-in Essential Contacts, scoped Data Access audit logs, and a keyless Workload
# Identity Federation pool for the agents and GitHub Actions.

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

resource "google_project" "k8s" {
  name                = "${var.project_id_prefix}-k8s"
  project_id          = "${var.project_id_prefix}-k8s"
  folder_id           = google_folder.ai_foundry.name
  billing_account     = var.billing_account_id
  auto_create_network = false
  labels = {
    workload = "k8s"
  }
}

resource "google_project_service" "infra" {
  for_each = var.infra_project_services

  project            = google_project.infra.project_id
  service            = each.value
  disable_on_destroy = false
}

# ---- Baseline organisation policies ------------------------------------------------------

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

# Public access to buckets is prevented everywhere.
resource "google_org_policy_policy" "public_access_prevention" {
  name   = "organizations/${var.org_id}/policies/storage.publicAccessPrevention"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      enforce = "TRUE"
    }
  }
}

# VMs use OS Login instead of project SSH keys.
resource "google_org_policy_policy" "require_os_login" {
  name   = "organizations/${var.org_id}/policies/compute.requireOsLogin"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      enforce = "TRUE"
    }
  }
}

# VMs use Shielded VM features.
resource "google_org_policy_policy" "require_shielded_vm" {
  name   = "organizations/${var.org_id}/policies/compute.requireShieldedVm"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      enforce = "TRUE"
    }
  }
}

# Projects do not get a default network.
resource "google_org_policy_policy" "skip_default_network_creation" {
  name   = "organizations/${var.org_id}/policies/compute.skipDefaultNetworkCreation"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      enforce = "TRUE"
    }
  }
}

# Opt-in Domain Restricted Sharing: only the given Cloud Identity customer IDs may receive IAM grants.
resource "google_org_policy_policy" "allowed_policy_member_domains" {
  count  = length(var.allowed_customer_ids) > 0 ? 1 : 0
  name   = "organizations/${var.org_id}/policies/iam.allowedPolicyMemberDomains"
  parent = "organizations/${var.org_id}"

  spec {
    rules {
      values {
        allowed_values = var.allowed_customer_ids
      }
    }
  }
}

# ---- Scoped Data Access audit logs (Secret Manager and IAM on workload projects) ---------

resource "google_project_iam_audit_config" "ai_foundry_secretmanager" {
  project = google_project.ai_foundry.project_id
  service = "secretmanager.googleapis.com"

  audit_log_config {
    log_type = "ADMIN_READ"
  }
  audit_log_config {
    log_type = "DATA_READ"
  }
  audit_log_config {
    log_type = "DATA_WRITE"
  }
}

resource "google_project_iam_audit_config" "ai_foundry_iam" {
  project = google_project.ai_foundry.project_id
  service = "iam.googleapis.com"

  audit_log_config {
    log_type = "ADMIN_READ"
  }
  audit_log_config {
    log_type = "DATA_READ"
  }
  audit_log_config {
    log_type = "DATA_WRITE"
  }
}

resource "google_project_iam_audit_config" "k8s_secretmanager" {
  project = google_project.k8s.project_id
  service = "secretmanager.googleapis.com"

  audit_log_config {
    log_type = "ADMIN_READ"
  }
  audit_log_config {
    log_type = "DATA_READ"
  }
  audit_log_config {
    log_type = "DATA_WRITE"
  }
}

resource "google_project_iam_audit_config" "k8s_iam" {
  project = google_project.k8s.project_id
  service = "iam.googleapis.com"

  audit_log_config {
    log_type = "ADMIN_READ"
  }
  audit_log_config {
    log_type = "DATA_READ"
  }
  audit_log_config {
    log_type = "DATA_WRITE"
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
      "projects/${google_project.k8s.number}",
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

  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  all_updates_rule {
    pubsub_topic   = google_pubsub_topic.budget_alerts.id
    schema_version = "1.0"
  }
}

# ---- Opt-in Essential Contacts -----------------------------------------------------------

resource "google_essential_contacts_contact" "owner" {
  count                               = var.essential_contact_email != "" ? 1 : 0
  parent                              = "organizations/${var.org_id}"
  email                               = var.essential_contact_email
  language_tag                        = "en"
  notification_category_subscriptions = ["SECURITY", "BILLING", "SUSPENSION", "LEGAL"]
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

# Opt-in GitHub Actions OIDC provider inside the same pool, locked to main and the deploy environment.
resource "google_iam_workload_identity_pool_provider" "github_actions" {
  count                              = var.enable_github_actions_wif ? 1 : 0
  project                            = google_project.infra.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.agents.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-actions"
  display_name                       = "github-actions"

  attribute_mapping = {
    "google.subject"                = "assertion.sub"
    "attribute.repository"          = "assertion.repository"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
    "attribute.ref"                 = "assertion.ref"
    "attribute.environment"         = "assertion.environment"
  }
  attribute_condition = "assertion.repository == \"${var.github_repository}\" && assertion.repository_owner_id == \"${var.github_repository_owner_id}\" && assertion.ref == \"refs/heads/main\" && assertion.environment == \"${var.github_deploy_environment}\""

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  lifecycle {
    precondition {
      condition     = var.github_repository != "" && var.github_repository_owner_id != ""
      error_message = "github_repository and github_repository_owner_id are required when enable_github_actions_wif is true."
    }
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
      "projects/${google_project.k8s.number}",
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
