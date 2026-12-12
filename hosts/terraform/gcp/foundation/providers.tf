# The provider signs in with the operator's application default credentials
# (`gcloud auth application-default login`), or with Workload Identity Federation once the
# pool below is in use. No service account key is ever made (org policy
# iam.disableServiceAccountKeyCreation below). user_project_override sends each API call's quota
# and billing to the bootstrap project, which is made by hand first because the Budget, Org
# Policy and Cloud Resource Manager APIs need a project that already has them enabled.
provider "google" {
  region                = var.primary_region
  user_project_override = true
  billing_project       = var.bootstrap_project_id
}
