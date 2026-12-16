# Local state outside the repository (STD-0004):
#   tofu init -backend-config="path=$HOME/.local/state/central-hub/gcp-workload-placement.tfstate"
terraform {
  backend "local" {}
}
