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
    {
      ref         = "block_wiki_admin_api"
      description = "Block the LeafWiki admin API on the public hostname"
      # Why this and not LeafWiki's roles alone: they remain the real check, but an
      # admin session cookie stolen from the public host would otherwise be enough,
      # so these routes are reachable only through wiki-admin (behind Access).
      # The list mirrors the RequireAdmin routes in LeafWiki. /api/users/me/* stays
      # open so editors can change their own password and TOTP; GET /api/branding
      # stays open because every page loads it.
      expression = join(" ", [
        "(http.host eq \"wiki.m1sk9.dev\" and (",
        "lower(http.request.uri.path) eq \"/api/users\"",
        "or (starts_with(lower(http.request.uri.path), \"/api/users/\") and not starts_with(lower(http.request.uri.path), \"/api/users/me/\"))",
        "or starts_with(lower(http.request.uri.path), \"/api/admin/\")",
        "or starts_with(lower(http.request.uri.path), \"/api/api-keys\")",
        "or lower(http.request.uri.path) eq \"/api/links/broken\"",
        "or (starts_with(lower(http.request.uri.path), \"/api/branding\") and http.request.method ne \"GET\")",
        "))",
      ])
      action  = "block"
      enabled = true
    },
  ]
}
