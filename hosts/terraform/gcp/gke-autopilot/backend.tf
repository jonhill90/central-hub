# State for this run folder only, outside the repository (STD-0004):
#   tofu init -backend-config="path=$HOME/.local/state/central-hub/gcp-gke-autopilot.tfstate"
# No secret value lands in this state: Secret Manager shells are empty and no service account key
# exists. Keep the state file 0600 all the same, because it lists project and network IDs.
terraform {
  backend "local" {}
}
