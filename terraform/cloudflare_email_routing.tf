# Cloudflare Email Routing (relay.m1sk9.dev only; the apex stays on Proton Mail)

resource "cloudflare_email_routing_dns" "relay" {
  zone_id   = local.cloudflare_zone_id
  subdomain = "relay"
}

resource "cloudflare_email_routing_address" "me" {
  account_id = local.cloudflare_account_id
  email      = "me@m1sk9.dev"
}

resource "cloudflare_email_routing_address" "valorant_friend" {
  account_id = local.cloudflare_account_id
  email      = var.valorant_friend_email
}

resource "cloudflare_email_routing_rule" "valorant" {
  zone_id = local.cloudflare_zone_id
  name    = "valorant@relay.m1sk9.dev"
  enabled = true

  matchers = [{
    type  = "literal"
    field = "to"
    value = "valorant@relay.m1sk9.dev"
  }]

  actions = [{
    type  = "worker"
    value = [cloudflare_workers_script.valorant_mail.script_name]
  }]

  depends_on = [
    cloudflare_email_routing_dns.relay,
    cloudflare_email_routing_address.valorant_friend,
  ]
}
