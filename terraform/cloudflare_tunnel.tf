# Cloudflare Tunnel for the k3s cluster (ArgoCD, Grafana, Otterwiki and Volans)
#
# Unlike the s1 tunnel, the connector is a Deployment inside the cluster, so the
# ingress targets are Service DNS names. All apps are plain HTTP behind the
# tunnel: TLS ends at Cloudflare, and ArgoCD is run with server.insecure for the
# same reason.

resource "cloudflare_zero_trust_tunnel_cloudflared" "k8s" {
  account_id    = local.cloudflare_account_id
  name          = "k8s"
  config_src    = "cloudflare"
  tunnel_secret = var.k8s_tunnel_secret
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "k8s" {
  account_id = local.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.k8s.id

  # A hostname without its own Access application is public, so the route to
  # Volans must not exist before the application does.
  depends_on = [cloudflare_zero_trust_access_application.volans]

  config = {
    ingress = [
      {
        hostname = "argocd.m1sk9.dev"
        service  = "http://argocd-server.argocd.svc.cluster.local:80"
      },
      {
        hostname = "grafana.m1sk9.dev"
        service  = "http://monitoring-grafana.monitoring.svc.cluster.local:80"
      },
      # No Access in front: the wiki is public to read, and Otterwiki's own
      # login gates writes.
      {
        hostname = "wiki.m1sk9.dev"
        service  = "http://otterwiki.otterwiki.svc.cluster.local:80"
      },
      {
        hostname = "volans.m1sk9.dev"
        service  = "http://volans.volans.svc.cluster.local:80"
      },
      {
        service = "http_status:404"
      }
    ]
  }
}

# DNS Record for ArgoCD
resource "cloudflare_dns_record" "argocd" {
  zone_id = local.cloudflare_zone_id
  name    = "argocd"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.k8s.id}.cfargotunnel.com"
  type    = "CNAME"
  ttl     = 1
  proxied = true
  comment = "Cloudflare Tunnel - ArgoCD (k8s)"
}

# DNS Record for Grafana
resource "cloudflare_dns_record" "grafana" {
  zone_id = local.cloudflare_zone_id
  name    = "grafana"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.k8s.id}.cfargotunnel.com"
  type    = "CNAME"
  ttl     = 1
  proxied = true
  comment = "Cloudflare Tunnel - Grafana (k8s)"
}

# DNS Record for Otterwiki
resource "cloudflare_dns_record" "wiki" {
  zone_id = local.cloudflare_zone_id
  name    = "wiki"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.k8s.id}.cfargotunnel.com"
  type    = "CNAME"
  ttl     = 1
  proxied = true
  comment = "Cloudflare Tunnel - Otterwiki (k8s)"
}

# DNS Record for Volans
resource "cloudflare_dns_record" "volans" {
  zone_id = local.cloudflare_zone_id
  name    = "volans"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.k8s.id}.cfargotunnel.com"
  type    = "CNAME"
  ttl     = 1
  proxied = true
  comment = "Cloudflare Tunnel - Volans (k8s)"

  # Same reason as the tunnel route above.
  depends_on = [cloudflare_zero_trust_access_application.volans]
}
