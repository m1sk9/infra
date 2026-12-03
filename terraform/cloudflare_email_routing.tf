# Cloudflare Email Routing (relay.m1sk9.dev only; the apex stays on Proton Mail)

# Why the relay subdomain is enabled in the dashboard, not by
# cloudflare_email_routing_dns: its `subdomain` argument is deprecated and the
# call fell through to the apex, where the API refuses it because Proton's MX
# records exist (code 2008). Only the dashboard flow is documented for
# subdomains (Email Routing > Settings > Subdomains), and it adds the MX/SPF
# records itself. It has to be done before the rule below is applied.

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

  depends_on = [cloudflare_email_routing_address.valorant_friend]
}
