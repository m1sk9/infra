# Cloudflare Tunnel for the Uppies host (status page and push endpoint)
#
# Separate from the k8s tunnel because its connector runs on the Lightsail host,
# not in the cluster, and that host must stay out of the k3s mesh. The ingress
# target is localhost: cloudflared runs with host networking next to Uppies.

resource "cloudflare_zero_trust_tunnel_cloudflared" "uppies" {
  account_id    = local.cloudflare_account_id
  name          = "uppies"
  config_src    = "cloudflare"
  tunnel_secret = var.uppies_tunnel_secret
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "uppies" {
  account_id = local.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.uppies.id
  config = {
    ingress = [
      # Why 404 for these paths instead of Access: the admin UI and the API are
      # reached over the tailnet only, so the public hostname has no use for them.
      # The first rule that matches wins, so this has to come before the catch-all
      # for the hostname.
      {
        hostname = "status-next.m1sk9.dev"
        path     = "^/(admin|api)(/|$)"
        service  = "http_status:404"
      },
      # Pushes from s1, s2 and the bots arrive on /push/{token} through here too.
      {
        hostname = "status-next.m1sk9.dev"
        service  = "http://localhost:8080"
      },
      {
        service = "http_status:404"
      }
    ]
  }
}

# The hostname during the parallel run with Better Stack. status.m1sk9.dev stays
# on Better Stack until the cut-over.
resource "cloudflare_dns_record" "status_next" {
  zone_id = local.cloudflare_zone_id
  name    = "status-next"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.uppies.id}.cfargotunnel.com"
  type    = "CNAME"
  ttl     = 1
  proxied = true
  comment = "Cloudflare Tunnel - Uppies (status page)"
}
