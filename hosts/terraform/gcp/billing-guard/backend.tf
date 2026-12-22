# State for this run folder only, outside the repository (STD-0004):
#   tofu init -backend-config="path=$HOME/.local/state/central-hub/gcp-billing-guard.tfstate"
# No secret value lands in this state and no service account key exists. Keep the state file 0600
# all the same, because it lists project IDs and budget topic/service account identifiers.
terraform {
  backend "local" {}
}
