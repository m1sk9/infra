# Cloudflare Zero Trust Access

# Kept although no application allows it: dropping the resource would delete the
# IdP, and re-adding GitHub as a login method is then a one-line allowed_idps change.
resource "cloudflare_zero_trust_access_identity_provider" "github" {
  account_id = local.cloudflare_account_id
  name       = "GitHub"
  type       = "github"
  config = {
    client_id     = var.github_client_id
    client_secret = var.github_client_secret
  }
}

# Why auto prompt stays off: it fires a browser passkey dialog on every visit,
# which gets in the way when enrolling a new key through the login page.
resource "cloudflare_zero_trust_access_identity_provider" "passkeys" {
  account_id = local.cloudflare_account_id
  name       = "Passkeys"
  type       = "passkeys"
  config = {
    login_page_auto_prompt = false
  }
}

# Cloudflare Zero Trust Access for the k3s cluster (ArgoCD and Grafana)
#
# Each app is covered twice. A self-hosted application puts the hostname behind
# the Passkeys IdP, so nothing about ArgoCD or Grafana is reachable before sign-in.
# A SaaS application then makes Access the OIDC provider for the app's own login,
# which is what lets each app map the signed-in email to a role — a self-hosted
# policy alone gives every allowed address the same access.
#
# Why Access as the OIDC provider rather than Dex: ArgoCD cannot use Passkeys
# or GitHub directly, and running Dex only to front the same IdP would add a
# component and a second set of OAuth credentials.
#
# The break-glass path is the local admin account in each app, which sits behind
# the self-hosted policy but not behind OIDC.
resource "cloudflare_zero_trust_access_policy" "k8s_admins" {
  account_id = local.cloudflare_account_id
  name       = "Allow k8s admins"
  decision   = "allow"

  include = [{
    email = {
      email = "me@m1sk9.dev"
    }
  }]
}

resource "cloudflare_zero_trust_access_application" "argocd" {
  account_id       = local.cloudflare_account_id
  name             = "ArgoCD"
  domain           = "argocd.m1sk9.dev"
  type             = "self_hosted"
  session_duration = "24h"

  allowed_idps = [cloudflare_zero_trust_access_identity_provider.passkeys.id]

  policies = [{
    id         = cloudflare_zero_trust_access_policy.k8s_admins.id
    precedence = 1
  }]
}

resource "cloudflare_zero_trust_access_application" "grafana" {
  account_id       = local.cloudflare_account_id
  name             = "Grafana"
  domain           = "grafana.m1sk9.dev"
  type             = "self_hosted"
  session_duration = "24h"

  allowed_idps = [cloudflare_zero_trust_access_identity_provider.passkeys.id]

  policies = [
    {
      id         = cloudflare_zero_trust_access_policy.k8s_admins.id
      precedence = 1
    },
    {
      id         = cloudflare_zero_trust_access_policy.grafana_mcp.id
      precedence = 2
    },
  ]
}

resource "cloudflare_zero_trust_access_application" "argocd_sso" {
  account_id = local.cloudflare_account_id
  name       = "ArgoCD SSO"
  type       = "saas"

  allowed_idps = [cloudflare_zero_trust_access_identity_provider.passkeys.id]

  saas_app = {
    auth_type     = "oidc"
    redirect_uris = ["https://argocd.m1sk9.dev/auth/callback"]
    grant_types   = ["authorization_code"]
    scopes        = ["openid", "email", "profile"]
  }

  policies = [{
    id         = cloudflare_zero_trust_access_policy.k8s_admins.id
    precedence = 1
  }]
}

resource "cloudflare_zero_trust_access_application" "grafana_sso" {
  account_id = local.cloudflare_account_id
  name       = "Grafana SSO"
  type       = "saas"

  allowed_idps = [cloudflare_zero_trust_access_identity_provider.passkeys.id]

  saas_app = {
    auth_type     = "oidc"
    redirect_uris = ["https://grafana.m1sk9.dev/login/generic_oauth"]
    grant_types   = ["authorization_code"]
    scopes        = ["openid", "email", "profile"]
  }

  policies = [{
    id         = cloudflare_zero_trust_access_policy.k8s_admins.id
    precedence = 1
  }]
}

# Volans, a personal viewer (volans.m1sk9.dev)
#
# Why not reuse k8s_admins: that policy grows whenever ArgoCD or Grafana gets
# another administrator, and none of them should be able to open the viewer.
#
# The Passkeys IdP is required by the policy as well as by allowed_idps, so adding
# a login method to the application alone does not let anybody in through it.
resource "cloudflare_zero_trust_access_policy" "volans_owner" {
  account_id = local.cloudflare_account_id
  name       = "Allow Volans owner"
  decision   = "allow"

  include = [{
    email = {
      email = "me@m1sk9.dev"
    }
  }]

  require = [{
    login_method = {
      id = cloudflare_zero_trust_access_identity_provider.passkeys.id
    }
  }]
}

# session_duration bounds the application token only; the global session set on
# cloudflare_zero_trust_organization decides when a new sign-in is needed.
resource "cloudflare_zero_trust_access_application" "volans" {
  account_id       = local.cloudflare_account_id
  name             = "Volans"
  domain           = "volans.m1sk9.dev"
  type             = "self_hosted"
  session_duration = "3h"

  allowed_idps = [cloudflare_zero_trust_access_identity_provider.passkeys.id]

  # Overrides the organization setting, which could otherwise admit a WARP
  # session in place of a passkey.
  allow_authenticate_via_warp = false

  policies = [{
    id         = cloudflare_zero_trust_access_policy.volans_owner.id
    precedence = 1
  }]
}

# The team domain (<team>.cloudflareaccess.com) is part of every OIDC endpoint.
data "cloudflare_zero_trust_organization" "this" {
  account_id = local.cloudflare_account_id
}

# Only the global session is managed here. Access reissues an expired application
# token without a prompt while this session is valid, so it is what actually forces
# a new passkey sign-in. It is account-wide: ArgoCD and Grafana follow it too.
import {
  to = cloudflare_zero_trust_organization.this
  id = local.cloudflare_account_id
}

resource "cloudflare_zero_trust_organization" "this" {
  account_id       = local.cloudflare_account_id
  session_duration = "3h"

  # Without this, every setting left out here would be cleared, the team domain
  # included. They stay as they are in the dashboard.
  lifecycle {
    ignore_changes = [
      auth_domain,
      deny_unmatched_requests,
      deny_unmatched_requests_exempted_zone_names,
      mfa_configuration_allowed,
      name,
      service_token_inactivity,
    ]
  }
}

# Uptime probe access for the ArgoCD, Grafana and Volans health endpoints (probed by
# Uppies)
#
# Why a service token at all: Access answers unauthenticated requests at the edge
# with a redirect to the IdP, before the origin is ever consulted. An external
# monitor that treats that redirect as success would be confirming Cloudflare is
# up and nothing else — it would keep reporting green with the cluster down. The
# token is what lets a probe reach the Pod and observe a real response.
#
# Why separate path-scoped applications instead of adding the token to the
# self-hosted policies above: Cloudflare evaluates the most specific path first and
# does not inherit rules from the broader application, so each of these grants one
# health path and nothing else. ArgoCD's /healthz, Grafana's /api/health and
# Volans's /healthz need no login and return a bare status, so a leaked token buys an
# attacker that and nothing more, while the apps themselves stay behind the Passkeys
# IdP.
#
# Note that this also means those paths stop being reachable from a browser
# signed in as an admin — non_identity admits service tokens only.
resource "cloudflare_zero_trust_access_service_token" "uptime" {
  account_id = local.cloudflare_account_id
  # The name predates the move to Uppies; renaming would only churn a live credential.
  name     = "betterstack-uptime"
  duration = "8760h" # 1 year; rotate by bumping client_secret_version

  # Why the previous secret expires in the past instead of after a grace period:
  # version 1 sat in HCP Terraform state during the December 2026 breach, so it
  # is invalidated at once rather than kept valid for a cutover.
  client_secret_version             = 2
  previous_client_secret_expires_at = "2026-12-12T00:00:00Z"
}

resource "cloudflare_zero_trust_access_policy" "uptime_probe" {
  account_id = local.cloudflare_account_id
  name       = "Allow uptime probe"
  decision   = "non_identity"

  include = [{
    service_token = {
      token_id = cloudflare_zero_trust_access_service_token.uptime.id
    }
  }]
}

resource "cloudflare_zero_trust_access_application" "argocd_health" {
  account_id = local.cloudflare_account_id
  name       = "ArgoCD Health"
  domain     = "argocd.m1sk9.dev/healthz"
  type       = "self_hosted"

  policies = [{
    id         = cloudflare_zero_trust_access_policy.uptime_probe.id
    precedence = 1
  }]
}

resource "cloudflare_zero_trust_access_application" "grafana_health" {
  account_id = local.cloudflare_account_id
  name       = "Grafana Health"
  domain     = "grafana.m1sk9.dev/api/health"
  type       = "self_hosted"

  policies = [{
    id         = cloudflare_zero_trust_access_policy.uptime_probe.id
    precedence = 1
  }]
}

resource "cloudflare_zero_trust_access_application" "volans_health" {
  account_id = local.cloudflare_account_id
  name       = "Volans Health"
  domain     = "volans.m1sk9.dev/healthz"
  type       = "self_hosted"

  policies = [{
    id         = cloudflare_zero_trust_access_policy.uptime_probe.id
    precedence = 1
  }]
}

# Grafana MCP server access
#
# The MCP server runs on a workstation and cannot complete a passkey login,
# so it presents a service token at the edge and a Grafana service account token
# (Viewer) at the origin. The Access token alone gets no further than Grafana's
# own login, which is why it is admitted to the whole hostname rather than scoped
# to /api like the health probes.
#
# Why a separate token from `uptime`: that one is stored in Uppies, this one
# on a workstation; keeping them apart lets either be revoked without the other.
resource "cloudflare_zero_trust_access_service_token" "grafana_mcp" {
  account_id = local.cloudflare_account_id
  name       = "grafana-mcp"
  duration   = "8760h" # 1 year; rotate by bumping client_secret_version

  # Why the previous secret expires in the past instead of after a grace period:
  # version 1 sat in HCP Terraform state during the December 2026 breach, so it
  # is invalidated at once rather than kept valid for a cutover.
  client_secret_version             = 2
  previous_client_secret_expires_at = "2026-12-12T00:00:00Z"
}

resource "cloudflare_zero_trust_access_policy" "grafana_mcp" {
  account_id = local.cloudflare_account_id
  name       = "Allow Grafana MCP server"
  decision   = "non_identity"

  include = [{
    service_token = {
      token_id = cloudflare_zero_trust_access_service_token.grafana_mcp.id
    }
  }]
}
