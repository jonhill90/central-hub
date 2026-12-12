# State for this run folder only. Local file on the operator's Mac, outside the repository
# (the owner, 2026-10-25: local state now). Give the path at init:
#   tofu init -backend-config="path=$HOME/.local/state/central-hub/gcp-foundation.tfstate"
# No secret lands in this state: nothing here makes a service account key or a secret value.
# Keep the state file 0600 all the same, because it lists the organisation, billing and project IDs.
terraform {
  backend "local" {}
}
