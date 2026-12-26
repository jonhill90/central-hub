# State for this run folder only. Local file, outside the repository:
#   tofu init -backend-config="path=<folder outside the repo>/home-workbench.tfstate"
terraform {
  backend "local" {}
}
