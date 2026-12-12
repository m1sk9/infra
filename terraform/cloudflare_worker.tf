# Cloudflare Workers

# m1sk9.dev - Portfolio (Zola static site served by Workers static assets)
#
# Why not a cloudflare_workers_script resource like the others below: the script
# and its assets are a per-commit Zola build artifact, deployed by wrangler from
# the m1sk9.dev repository. Terraform cannot own content it does not build, so
# `script` is a plain string literal instead of a resource reference and the
# ownership boundary is: wrangler owns the script, Terraform owns the routing.
#
# Why not a cloudflare_workers_custom_domain: a custom domain owns the hostname's
# DNS record itself, so adopting it would mean destroying and recreating the apex
# record — a downtime window on the way in, and a record to rebuild on the way
# out. A route attaches to the existing proxied record instead: the cutover and
# the rollback are a single route being added or removed, with the CNAME left
# untouched (see cloudflare_dns_record.portfolio).
#
# Why not a cloudflare_workers_script_subdomain resource: wrangler touches the
# workers.dev subdomain on every deploy, so Terraform would fight it on each
# run. The exposure is disabled on the wrangler side (`workers_dev = false`).
resource "cloudflare_workers_route" "portfolio" {
  zone_id = local.cloudflare_zone_id
  pattern = "m1sk9.dev/*"
  script  = "m1sk9-dev"
}

# blog.m1sk9.dev - Redirect to m1sk9.dev/posts/ with Mastodon rel="me"
resource "cloudflare_workers_script" "blog" {
  account_id         = local.cloudflare_account_id
  script_name        = "blog-redirect"
  content_file       = "${path.module}/workers/blog.js"
  content_sha256     = filesha256("${path.module}/workers/blog.js")
  main_module        = "blog.js"
  compatibility_date = "2024-09-23"
}

resource "cloudflare_workers_custom_domain" "blog" {
  account_id = local.cloudflare_account_id
  zone_id    = local.cloudflare_zone_id
  hostname   = "blog.m1sk9.dev"
  service    = cloudflare_workers_script.blog.script_name
}

# Custom domain only — disable the workers.dev subdomain exposure.
resource "cloudflare_workers_script_subdomain" "blog" {
  account_id       = local.cloudflare_account_id
  script_name      = cloudflare_workers_script.blog.script_name
  enabled          = false
  previews_enabled = false
}

# ua.m1sk9.dev - User-Agent echo service
resource "cloudflare_workers_script" "ua" {
  account_id         = local.cloudflare_account_id
  script_name        = "ua-echo"
  content_file       = "${path.module}/workers/ua.js"
  content_sha256     = filesha256("${path.module}/workers/ua.js")
  main_module        = "ua.js"
  compatibility_date = "2024-09-23"
}

resource "cloudflare_workers_custom_domain" "ua" {
  account_id = local.cloudflare_account_id
  zone_id    = local.cloudflare_zone_id
  hostname   = "ua.m1sk9.dev"
  service    = cloudflare_workers_script.ua.script_name
}

# Custom domain only — disable the workers.dev subdomain exposure.
resource "cloudflare_workers_script_subdomain" "ua" {
  account_id       = local.cloudflare_account_id
  script_name      = cloudflare_workers_script.ua.script_name
  enabled          = false
  previews_enabled = false
}

# ip.m1sk9.dev - Client IP / ISP / FQDN / User-Agent viewer
resource "cloudflare_workers_script" "ip" {
  account_id         = local.cloudflare_account_id
  script_name        = "ip-info"
  content_file       = "${path.module}/workers/ip.js"
  content_sha256     = filesha256("${path.module}/workers/ip.js")
  main_module        = "ip.js"
  compatibility_date = "2026-10-01"
}

resource "cloudflare_workers_custom_domain" "ip" {
  account_id = local.cloudflare_account_id
  zone_id    = local.cloudflare_zone_id
  hostname   = "ip.m1sk9.dev"
  service    = cloudflare_workers_script.ip.script_name
}

# Custom domain only — disable the workers.dev subdomain exposure.
resource "cloudflare_workers_script_subdomain" "ip" {
  account_id       = local.cloudflare_account_id
  script_name      = cloudflare_workers_script.ip.script_name
  enabled          = false
  previews_enabled = false
}

# working.m1sk9.dev - Work hours calculator
resource "cloudflare_workers_script" "working" {
  account_id         = local.cloudflare_account_id
  script_name        = "work-hours"
  content_file       = "${path.module}/workers/working.js"
  content_sha256     = filesha256("${path.module}/workers/working.js")
  main_module        = "working.js"
  compatibility_date = "2025-05-01"
}

resource "cloudflare_workers_custom_domain" "working" {
  account_id = local.cloudflare_account_id
  zone_id    = local.cloudflare_zone_id
  hostname   = "working.m1sk9.dev"
  service    = cloudflare_workers_script.working.script_name
}

# Custom domain only — disable the workers.dev subdomain exposure.
resource "cloudflare_workers_script_subdomain" "working" {
  account_id       = local.cloudflare_account_id
  script_name      = cloudflare_workers_script.working.script_name
  enabled          = false
  previews_enabled = false
}

# leak-alert - Discord alert when a secret-looking path is answered with 2xx
#
# Why HTTP requests rather than Firewall events: a leak is a request that got
# through, so it never appears among the mitigated events. The Worker reads
# httpRequestsAdaptiveGroups every 15 minutes and posts to Discord only when
# something like /.git/config or /.env returned 2xx outside the catch-all
# Workers (see the comment in workers/leak-alert.js).
#
# Why an API token instead of the Analytics SQL binding, which needs none: that
# binding is configured through wrangler only, and provider v5.27.0 has no
# binding type for it. The token is scoped to Zone Analytics Read on m1sk9.dev.
#
# No route or custom domain: the Worker has only a scheduled handler.
resource "cloudflare_workers_script" "leak_alert" {
  account_id         = local.cloudflare_account_id
  script_name        = "leak-alert"
  content_file       = "${path.module}/workers/leak-alert.js"
  content_sha256     = filesha256("${path.module}/workers/leak-alert.js")
  main_module        = "leak-alert.js"
  compatibility_date = "2026-10-01"

  bindings = [
    {
      name = "ZONE_TAG"
      type = "plain_text"
      text = local.cloudflare_zone_id
    },
    {
      name = "DISCORD_MENTION_USER_ID"
      type = "plain_text"
      text = "586824421470109716"
    },
    {
      name = "CF_ANALYTICS_TOKEN"
      type = "secret_text"
      text = var.leak_alert_cloudflare_api_token
    },
    {
      name = "DISCORD_WEBHOOK_URL"
      type = "secret_text"
      text = var.leak_alert_discord_webhook_url
    },
  ]
}

resource "cloudflare_workers_cron_trigger" "leak_alert" {
  account_id  = local.cloudflare_account_id
  script_name = cloudflare_workers_script.leak_alert.script_name
  schedules = [{
    cron = "*/15 * * * *"
  }]
}

# Scheduled only — disable the workers.dev subdomain exposure.
resource "cloudflare_workers_script_subdomain" "leak_alert" {
  account_id       = local.cloudflare_account_id
  script_name      = cloudflare_workers_script.leak_alert.script_name
  enabled          = false
  previews_enabled = false
}

# AWS alert: forwards AWS Budgets and Cost Anomaly Detection notifications from
# the billing-alerts SNS topic (aws/billing-alerts.yaml) to Discord.
#
# Why an HTTPS subscription to a Worker instead of a Lambda behind the topic:
# the management account keeps no compute, and Discord is not a target of AWS's
# own chat integrations. The endpoint (aws-alert.<subdomain>.workers.dev) is
# public, so every message is checked against the SNS signature and the
# expected topic before anything is sent.
resource "cloudflare_workers_script" "aws_alert" {
  account_id         = local.cloudflare_account_id
  script_name        = "aws-alert"
  content_file       = "${path.module}/workers/aws-alert.js"
  content_sha256     = filesha256("${path.module}/workers/aws-alert.js")
  main_module        = "aws-alert.js"
  compatibility_date = "2026-10-01"

  bindings = [
    {
      name = "TOPIC_ARN"
      type = "plain_text"
      text = "arn:aws:sns:us-east-1:244483523119:billing-alerts"
    },
    {
      name = "DISCORD_MENTION_USER_ID"
      type = "plain_text"
      text = "586824421470109716"
    },
    {
      name = "DISCORD_WEBHOOK_URL"
      type = "secret_text"
      text = var.aws_alert_discord_webhook_url
    },
  ]
}

# Why workers.dev instead of a custom domain on m1sk9.dev: Bot Fight Mode covers
# the zone and answers SNS deliveries from AWS address space with a managed
# challenge, and the Free plan cannot exempt a path from it. workers.dev is
# outside the zone; the Worker's own signature check is what guards it.
resource "cloudflare_workers_script_subdomain" "aws_alert" {
  account_id       = local.cloudflare_account_id
  script_name      = cloudflare_workers_script.aws_alert.script_name
  enabled          = true
  previews_enabled = false
}
