# Cloudflare WAF custom rules (zone entrypoint of http_request_firewall_custom).
#
# Why every custom rule lives in this one resource: the phase has a single zone
# entrypoint ruleset, so a second cloudflare_ruleset for the same phase would
# fight this one over the same object.

resource "cloudflare_ruleset" "waf_custom" {
  zone_id     = local.cloudflare_zone_id
  name        = "default"
  description = "Zone-level WAF custom rules"
  kind        = "zone"
  phase       = "http_request_firewall_custom"

  rules = [
    {
      ref         = "block_php"
      description = "Block .php requests (nothing here runs PHP)"
      # Why not rely on Bot Fight Mode: it only challenges what it scores as a
      # bot, and a plain client asking for /x.php still reaches the Worker.
      expression = "(http.request.uri.path.extension eq \"php\")"
      action     = "block"
      enabled    = true
    },
  ]
}

# Configuration rules (zone entrypoint of http_config_settings).
#
# Web Analytics (cloudflare_web_analytics_site.portfolio) is installed for the
# whole zone and would add its beacon to the viewer's pages. Why not a Web
# Analytics rule: the Free plan allows none of them.
#
# JavaScript Detections cannot be switched off while Bot Fight Mode is on. Volans
# opts out by itself with `Cache-Control: no-transform`, which Cloudflare honours.
resource "cloudflare_ruleset" "config_settings" {
  zone_id     = local.cloudflare_zone_id
  name        = "default"
  description = "Zone-level configuration rules"
  kind        = "zone"
  phase       = "http_config_settings"

  rules = [
    {
      ref         = "volans_no_injection"
      description = "Inject nothing into the pages of Volans"
      expression  = "(http.host eq \"volans.m1sk9.dev\")"
      action      = "set_config"
      action_parameters = {
        disable_rum       = true
        disable_zaraz     = true
        email_obfuscation = false
        rocket_loader     = false
      }
      enabled = true
    },
  ]
}
