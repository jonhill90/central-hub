# Offline tests for gcp/foundation: the provider is mocked, so no Google Cloud sign-in is needed
# and nothing is made in Google Cloud (STD-0005). Values are made up, as in gcp.tfvars.example.
# The runs use apply, which with a mocked provider only fills in values.

mock_provider "google" {
  mock_resource "google_folder" {
    defaults = {
      name = "folders/111111111111"
    }
  }
  mock_resource "google_project" {
    defaults = {
      number = "222222222222"
    }
  }
  mock_resource "google_pubsub_topic" {
    defaults = {
      id = "projects/prj-example-infra/topics/budget-alerts"
    }
  }
  mock_resource "google_pubsub_subscription" {
    defaults = {
      id = "projects/prj-example-infra/subscriptions/budget-alerts-kill-switch"
    }
  }
  mock_resource "google_iam_workload_identity_pool" {
    defaults = {
      name = "projects/222222222222/locations/global/workloadIdentityPools/agent-pool"
    }
  }
  mock_resource "google_iam_workload_identity_pool_provider" {
    defaults = {
      name = "projects/222222222222/locations/global/workloadIdentityPools/agent-pool/providers/agent-oidc"
    }
  }
  mock_resource "google_service_account" {
    defaults = {
      name  = "projects/prj-example-infra/serviceAccounts/agent-gcp@prj-example-infra.iam.gserviceaccount.com"
      email = "agent-gcp@prj-example-infra.iam.gserviceaccount.com"
    }
  }
}

# The mock provider gives every google_project the same mocked number (222222222222), so the
# budget filter's set(string) of project numbers collapses to one element. Give each project
# its own number so the filter holds all three.
override_resource {
  target = google_project.infra
  values = {
    number = "111111111111"
  }
}

override_resource {
  target = google_project.ai_foundry
  values = {
    number = "222222222222"
  }
}

override_resource {
  target = google_project.k8s
  values = {
    number = "333333333333"
  }
}

variables {
  org_id               = "000000000000"
  billing_account_id   = "000000-000000-000000"
  bootstrap_project_id = "prj-example-bootstrap"
  project_id_prefix    = "prj-example"
  oidc_issuer_uri      = "https://oidc.example.com"
  oidc_allowed_subject = "agent-example"
}

run "three_projects_in_two_folders" {
  command = apply

  assert {
    condition     = google_project.infra.project_id == "prj-example-infra" && google_project.ai_foundry.project_id == "prj-example-ai-foundry" && google_project.k8s.project_id == "prj-example-k8s"
    error_message = "The project IDs must be <prefix>-infra, <prefix>-ai-foundry and <prefix>-k8s."
  }
  assert {
    condition     = google_project.infra.billing_account == "000000-000000-000000" && google_project.ai_foundry.billing_account == "000000-000000-000000" && google_project.k8s.billing_account == "000000-000000-000000"
    error_message = "All projects must have the billing account attached."
  }
  assert {
    condition     = google_folder.infra.display_name == "fldr-infra" && google_folder.ai_foundry.display_name == "fldr-ai-foundry"
    error_message = "The folders must be fldr-infra and fldr-ai-foundry."
  }
  assert {
    condition     = google_project.k8s.folder_id == google_folder.ai_foundry.name
    error_message = "The k8s project must sit under fldr-ai-foundry."
  }
  assert {
    condition     = output.k8s_project_id == "prj-example-k8s" && output.project_ids.k8s == "prj-example-k8s"
    error_message = "The k8s project ID must be exported for gcp/gke-autopilot."
  }
}

run "eight_baseline_org_policies" {
  command = apply

  assert {
    condition     = endswith(google_org_policy_policy.disable_service_account_key_creation.name, "/policies/iam.disableServiceAccountKeyCreation") && google_org_policy_policy.disable_service_account_key_creation.spec[0].rules[0].enforce == "TRUE"
    error_message = "Service account key creation must be disabled."
  }
  assert {
    condition     = endswith(google_org_policy_policy.resource_locations.name, "/policies/gcp.resourceLocations") && contains(google_org_policy_policy.resource_locations.spec[0].rules[0].values[0].allowed_values, "in:us-locations")
    error_message = "Resource locations must default to the US value group."
  }
  assert {
    condition     = endswith(google_org_policy_policy.uniform_bucket_level_access.name, "/policies/storage.uniformBucketLevelAccess") && google_org_policy_policy.uniform_bucket_level_access.spec[0].rules[0].enforce == "TRUE"
    error_message = "Uniform bucket-level access must be enforced."
  }
  assert {
    condition     = endswith(google_org_policy_policy.vm_external_ip_access.name, "/policies/compute.vmExternalIpAccess") && google_org_policy_policy.vm_external_ip_access.spec[0].rules[0].deny_all == "TRUE"
    error_message = "External IP addresses on VMs must be denied by default."
  }
  assert {
    condition     = endswith(google_org_policy_policy.public_access_prevention.name, "/policies/storage.publicAccessPrevention") && google_org_policy_policy.public_access_prevention.spec[0].rules[0].enforce == "TRUE"
    error_message = "Public access prevention must be enforced on buckets."
  }
  assert {
    condition     = endswith(google_org_policy_policy.require_os_login.name, "/policies/compute.requireOsLogin") && google_org_policy_policy.require_os_login.spec[0].rules[0].enforce == "TRUE"
    error_message = "OS Login must be required on VMs."
  }
  assert {
    condition     = endswith(google_org_policy_policy.require_shielded_vm.name, "/policies/compute.requireShieldedVm") && google_org_policy_policy.require_shielded_vm.spec[0].rules[0].enforce == "TRUE"
    error_message = "Shielded VM features must be required on VMs."
  }
  assert {
    condition     = endswith(google_org_policy_policy.skip_default_network_creation.name, "/policies/compute.skipDefaultNetworkCreation") && google_org_policy_policy.skip_default_network_creation.spec[0].rules[0].enforce == "TRUE"
    error_message = "Default network creation must be skipped."
  }
  assert {
    condition     = length(google_org_policy_policy.allowed_policy_member_domains) == 0
    error_message = "Domain Restricted Sharing must stay opt-in (off when allowed_customer_ids is empty)."
  }
}

run "budget_of_35_dollars_with_forecast_rule" {
  command = apply

  assert {
    condition     = google_billing_budget.monthly.amount[0].specified_amount[0].units == "35" && google_billing_budget.monthly.amount[0].specified_amount[0].currency_code == "USD"
    error_message = "The default budget must be 35 US dollars."
  }
  assert {
    condition     = length(google_billing_budget.monthly.threshold_rules) == 5
    error_message = "The budget must have four current-spend thresholds plus one FORECASTED_SPEND rule."
  }
  assert {
    condition     = contains(google_billing_budget.monthly.threshold_rules[*].spend_basis, "FORECASTED_SPEND")
    error_message = "The monthly budget must include a FORECASTED_SPEND threshold rule."
  }
  assert {
    condition     = length(google_billing_budget.monthly.budget_filter[0].projects) == 3 && contains(google_billing_budget.monthly.budget_filter[0].projects, "projects/222222222222")
    error_message = "The budget filter must include the three projects (infra, ai-foundry and k8s)."
  }
  assert {
    condition     = output.budget_topic_id == "projects/prj-example-infra/topics/budget-alerts"
    error_message = "The budget topic output must point at budget-alerts."
  }
}

run "keyless_workload_identity_federation" {
  command = apply

  assert {
    condition     = google_iam_workload_identity_pool_provider.agents_oidc.oidc[0].issuer_uri == "https://oidc.example.com"
    error_message = "The provider must use the given OIDC issuer."
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.agents_oidc.attribute_condition == "assertion.sub == \"agent-example\""
    error_message = "The provider must let in only the given subject."
  }
  assert {
    condition     = google_service_account_iam_member.agent_workload_identity_user.role == "roles/iam.workloadIdentityUser"
    error_message = "The OIDC subject must bind roles/iam.workloadIdentityUser on the agent service account."
  }
  assert {
    condition     = output.workload_identity_pool_name == "projects/222222222222/locations/global/workloadIdentityPools/agent-pool"
    error_message = "The WIF pool name must be exported for gcp/gke-autopilot."
  }
  assert {
    condition     = length(google_iam_workload_identity_pool_provider.github_actions) == 0 && output.github_workload_identity_provider_name == null
    error_message = "GitHub Actions WIF must stay opt-in and null by default."
  }
}

run "scoped_data_access_audit_logs" {
  command = apply

  assert {
    condition     = google_project_iam_audit_config.ai_foundry_secretmanager.service == "secretmanager.googleapis.com" && google_project_iam_audit_config.ai_foundry_secretmanager.project == "prj-example-ai-foundry"
    error_message = "Secret Manager Data Access logs must be enabled on the AI foundry project."
  }
  assert {
    condition     = contains(google_project_iam_audit_config.ai_foundry_iam.audit_log_config[*].log_type, "DATA_READ") && google_project_iam_audit_config.ai_foundry_iam.service == "iam.googleapis.com"
    error_message = "IAM Data Access logs must be enabled on the AI foundry project."
  }
  assert {
    condition     = google_project_iam_audit_config.k8s_secretmanager.service == "secretmanager.googleapis.com" && google_project_iam_audit_config.k8s_secretmanager.project == "prj-example-k8s"
    error_message = "Secret Manager Data Access logs must be enabled on the k8s project."
  }
  assert {
    condition     = google_project_iam_audit_config.k8s_iam.service == "iam.googleapis.com" && google_project_iam_audit_config.k8s_iam.project == "prj-example-k8s"
    error_message = "IAM Data Access logs must be enabled on the k8s project."
  }
}

run "refuses_a_malformed_org_id" {
  command = plan

  variables {
    org_id = "organizations/000000000000"
  }

  expect_failures = [var.org_id]
}

run "opt_in_budget_kill_switch_and_credit_pool" {
  command = apply

  variables {
    enable_budget_kill_switch = true
    credit_pool_budget_usd    = 300
  }

  assert {
    condition     = length(google_billing_budget.credit_pool) == 1 && google_billing_budget.credit_pool[0].amount[0].specified_amount[0].units == "300"
    error_message = "Opt-in credit pool budget must be created with 300 USD ceiling."
  }
  assert {
    condition     = length(google_service_account.budget_kill_switch) == 1 && google_service_account.budget_kill_switch[0].account_id == "budget-kill-switch"
    error_message = "Opt-in keyless budget-kill-switch service account must be created."
  }
  assert {
    condition     = length(google_pubsub_subscription.budget_kill_switch) == 1 && google_pubsub_subscription.budget_kill_switch[0].name == "budget-alerts-kill-switch"
    error_message = "Opt-in Pub/Sub kill-switch subscription must bind to budget-alerts."
  }
  assert {
    condition     = length(google_pubsub_subscription_iam_member.budget_kill_switch_subscriber) == 1 && google_pubsub_subscription_iam_member.budget_kill_switch_subscriber[0].role == "roles/pubsub.subscriber"
    error_message = "Opt-in kill-switch service account must have roles/pubsub.subscriber on the subscription."
  }
  assert {
    condition     = output.budget_kill_switch_service_account_email != null && output.budget_kill_switch_subscription_id != null
    error_message = "Opt-in kill-switch outputs must be exported when enabled."
  }
}

run "opt_in_github_actions_wif_and_domain_restricted_sharing" {
  command = apply

  variables {
    enable_github_actions_wif  = true
    github_repository          = "example/central-hub"
    github_repository_owner_id = "123456789"
    github_deploy_environment  = "gcp-gke-deploy"
    essential_contact_email    = "ops@example.com"
    allowed_customer_ids       = ["C0example01"]
  }

  assert {
    condition     = length(google_iam_workload_identity_pool_provider.github_actions) == 1 && google_iam_workload_identity_pool_provider.github_actions[0].workload_identity_pool_provider_id == "github-actions"
    error_message = "Opt-in GitHub Actions provider must be created inside agent-pool."
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.github_actions[0].oidc[0].issuer_uri == "https://token.actions.githubusercontent.com"
    error_message = "The GitHub Actions provider must use the GitHub OIDC issuer."
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.github_actions[0].attribute_condition == "assertion.repository == \"example/central-hub\" && assertion.repository_owner_id == \"123456789\" && assertion.ref == \"refs/heads/main\" && assertion.environment == \"gcp-gke-deploy\""
    error_message = "The provider condition must lock to the repository, owner, refs/heads/main and the deploy environment."
  }
  assert {
    condition     = output.github_workload_identity_provider_name != null
    error_message = "The GitHub WIF provider name must be exported when enabled."
  }
  assert {
    condition     = length(google_org_policy_policy.allowed_policy_member_domains) == 1 && google_org_policy_policy.allowed_policy_member_domains[0].spec[0].rules[0].values[0].allowed_values[0] == "C0example01"
    error_message = "Domain Restricted Sharing must allow only the given customer IDs when set."
  }
  assert {
    condition     = length(google_essential_contacts_contact.owner) == 1 && google_essential_contacts_contact.owner[0].email == "ops@example.com"
    error_message = "Essential Contacts must be created when an email is set."
  }
  assert {
    condition     = contains(google_essential_contacts_contact.owner[0].notification_category_subscriptions, "SECURITY") && contains(google_essential_contacts_contact.owner[0].notification_category_subscriptions, "BILLING")
    error_message = "Essential Contacts must subscribe to SECURITY and BILLING."
  }
}

run "refuses_github_wif_without_repository" {
  command = plan

  variables {
    enable_github_actions_wif = true
  }

  expect_failures = [
    google_iam_workload_identity_pool_provider.github_actions,
  ]
}

run "refuses_a_cel_breaking_deploy_environment" {
  command = plan

  variables {
    enable_github_actions_wif  = true
    github_repository          = "example/central-hub"
    github_repository_owner_id = "123456789"
    github_deploy_environment  = "gcp-gke-deploy\" || assertion.ref == \"refs/heads/main"
  }

  expect_failures = [
    var.github_deploy_environment,
  ]
}
