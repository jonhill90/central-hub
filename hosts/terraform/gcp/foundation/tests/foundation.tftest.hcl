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

variables {
  org_id               = "000000000000"
  billing_account_id   = "000000-000000-000000"
  bootstrap_project_id = "prj-example-bootstrap"
  project_id_prefix    = "prj-example"
  oidc_issuer_uri      = "https://oidc.example.com"
  oidc_allowed_subject = "agent-example"
}

run "two_projects_in_two_folders" {
  command = apply

  assert {
    condition     = google_project.infra.project_id == "prj-example-infra" && google_project.ai_foundry.project_id == "prj-example-ai-foundry"
    error_message = "The two project IDs must be <prefix>-infra and <prefix>-ai-foundry."
  }
  assert {
    condition     = google_project.infra.billing_account == "000000-000000-000000" && google_project.ai_foundry.billing_account == "000000-000000-000000"
    error_message = "Both projects must have the billing account attached."
  }
  assert {
    condition     = google_folder.infra.display_name == "fldr-infra" && google_folder.ai_foundry.display_name == "fldr-ai-foundry"
    error_message = "The folders must be fldr-infra and fldr-ai-foundry."
  }
}

run "four_baseline_org_policies" {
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
}

run "budget_of_35_dollars_with_four_alerts" {
  command = apply

  assert {
    condition     = google_billing_budget.monthly.amount[0].specified_amount[0].units == "35" && google_billing_budget.monthly.amount[0].specified_amount[0].currency_code == "USD"
    error_message = "The default budget must be 35 US dollars."
  }
  assert {
    condition     = length(google_billing_budget.monthly.threshold_rules) == 4
    error_message = "The budget must alert at four thresholds (50, 80, 95 and 100 percent)."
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
}
