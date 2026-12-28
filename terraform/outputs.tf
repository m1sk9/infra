# Cloudflare outputs

output "account_id" {
  description = "Cloudflare Account ID"
  value       = local.cloudflare_account_id
}

# k3s cluster access (ArgoCD and Grafana)
#
# These feed SealedSecrets and the ArgoCD / Grafana configuration under k8s/, so
# they are read with `tofu output` and sealed by hand rather than copied
# into the vault. The secrets are sensitive for the same reason as the heartbeat
# URLs above: each one is the only credential involved.

output "k8s_tunnel_token" {
  description = "Connector token for the k8s Cloudflare Tunnel"
  # Why built here instead of read from the API: the token endpoint accepts only
  # write permissions, and plan runs with a read-only token.
  value = base64encode(jsonencode({
    a = local.cloudflare_account_id
    t = cloudflare_zero_trust_tunnel_cloudflared.k8s.id
    s = var.k8s_tunnel_secret
  }))
  sensitive = true
}

output "uppies_tunnel_token" {
  description = "Connector token for the Uppies Cloudflare Tunnel"
  # Built here for the same reason as k8s_tunnel_token.
  value = base64encode(jsonencode({
    a = local.cloudflare_account_id
    t = cloudflare_zero_trust_tunnel_cloudflared.uppies.id
    s = var.uppies_tunnel_secret
  }))
  sensitive = true
}

output "argocd_oidc_issuer" {
  description = "OIDC issuer URL of the ArgoCD SSO application"
  value       = "https://${data.cloudflare_zero_trust_organization.this.auth_domain}/cdn-cgi/access/sso/oidc/${cloudflare_zero_trust_access_application.argocd_sso.saas_app.client_id}"
}

output "argocd_oidc_client_id" {
  description = "OIDC client ID of the ArgoCD SSO application"
  value       = cloudflare_zero_trust_access_application.argocd_sso.saas_app.client_id
}

output "argocd_oidc_client_secret" {
  description = "OIDC client secret of the ArgoCD SSO application"
  value       = cloudflare_zero_trust_access_application.argocd_sso.saas_app.client_secret
  sensitive   = true
}

output "grafana_oidc_issuer" {
  description = "OIDC issuer URL of the Grafana SSO application"
  value       = "https://${data.cloudflare_zero_trust_organization.this.auth_domain}/cdn-cgi/access/sso/oidc/${cloudflare_zero_trust_access_application.grafana_sso.saas_app.client_id}"
}

output "grafana_oidc_client_id" {
  description = "OIDC client ID of the Grafana SSO application"
  value       = cloudflare_zero_trust_access_application.grafana_sso.saas_app.client_id
}

output "grafana_oidc_client_secret" {
  description = "OIDC client secret of the Grafana SSO application"
  value       = cloudflare_zero_trust_access_application.grafana_sso.saas_app.client_secret
  sensitive   = true
}

# Volans (copied into its Deployment by hand; an audience tag is not a secret)

output "volans_access_aud" {
  description = "Audience (AUD) tag of the Volans Access application"
  value       = cloudflare_zero_trust_access_application.volans.aud
}

# Grafana MCP server (read into mise.local.toml on the workstation)

output "grafana_mcp_access_client_id" {
  description = "Cloudflare Access service token client ID for the Grafana MCP server"
  value       = cloudflare_zero_trust_access_service_token.grafana_mcp.client_id
}

output "grafana_mcp_access_client_secret" {
  description = "Cloudflare Access service token client secret for the Grafana MCP server"
  value       = cloudflare_zero_trust_access_service_token.grafana_mcp.client_secret
  sensitive   = true
}

# Health-check probe (Uppies sends these as request headers to ArgoCD and Grafana)

output "uptime_access_client_id" {
  description = "Cloudflare Access service token client ID for the health-check probe"
  value       = cloudflare_zero_trust_access_service_token.uptime.client_id
}

output "uptime_access_client_secret" {
  description = "Cloudflare Access service token client secret for the health-check probe"
  value       = cloudflare_zero_trust_access_service_token.uptime.client_secret
  sensitive   = true
}
