terraform {
  # Why credentials stay out of this block: CI assumes a GitHub OIDC role through
  # environment variables, and a local run picks its SSO profile with AWS_PROFILE.
  backend "s3" {
    bucket       = "m1sk9-infra-tfstate-787175"
    key          = "infra/terraform.tfstate"
    region       = "ap-northeast-1"
    encrypt      = true
    use_lockfile = true
  }

  required_version = ">= 1.13.11"

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "5.30.0"
    }
    betteruptime = {
      source  = "BetterStackHQ/better-uptime"
      version = "0.22.5"
    }
  }
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

provider "betteruptime" {
  api_token = var.betteruptime_api_token
}
