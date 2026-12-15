# terraform

`m1sk9.dev` の Cloudflare リソースと，Better Stack の死活監視を [OpenTofu](https://opentofu.org/) で管理します．ディレクトリ名や CI の job 名は，Terraform を使っていた頃のまま残しています．

State は AWS の S3 バケット `m1sk9-infra-tfstate-787175` (`ap-northeast-1`，key: `infra/terraform.tfstate`) に置き，`use_lockfile` で lock しています．バケットと CI 用の IAM Role は [`aws/`](../aws/README.md) で管理しています．

## 管理対象

| ファイル | 内容 |
|---|---|
| [`cloudflare_dns_record.tf`](./cloudflare_dns_record.tf) | DNS レコード (Proton Mail，GitHub Pages，Bluesky / Discord の検証など) |
| [`cloudflare_tunnel.tf`](./cloudflare_tunnel.tf) | k3s クラスタ向けの Cloudflare Tunnel (`argocd.m1sk9.dev`，`grafana.m1sk9.dev`，`wiki.m1sk9.dev`) |
| [`cloudflare_tunnel_uppies.tf`](./cloudflare_tunnel_uppies.tf) | Uppies のホスト (AWS Lightsail) 向けの Cloudflare Tunnel (`status-next.m1sk9.dev`)．`/admin` と `/api` は 404 を返し，tailnet からだけ開く |
| [`cloudflare_access.tf`](./cloudflare_access.tf) | Zero Trust Access (GitHub / Passkeys IdP，ArgoCD / Grafana の Access と OIDC，monitor 用と Grafana MCP 用の service token) |
| [`cloudflare_worker.tf`](./cloudflare_worker.tf) | Workers とそのカスタムドメイン・ルート．スクリプト本体は [`workers/`](./workers) にあります |
| [`cloudflare_r2_bucket.tf`](./cloudflare_r2_bucket.tf) | R2 バケット (restic バックアップ用) |
| [`cloudflare_ruleset.tf`](./cloudflare_ruleset.tf) | WAF カスタムルール |
| [`cloudflare_zone_setting.tf`](./cloudflare_zone_setting.tf) | ゾーン設定 (SSL，HSTS，最小 TLS バージョンなど) |
| [`cloudflare_bot_management.tf`](./cloudflare_bot_management.tf) | Bot Fight Mode |
| [`cloudflare_web_analytics.tf`](./cloudflare_web_analytics.tf) | Web Analytics |
| [`betteruptime_heartbeat.tf`](./betteruptime_heartbeat.tf) | Better Stack の heartbeat (Uppies の見張り用を含む) |
| [`betteruptime_monitor.tf`](./betteruptime_monitor.tf) | Better Stack の HTTP monitor (ArgoCD，Grafana) |
| [`betteruptime_status_page.tf`](./betteruptime_status_page.tf) | ステータスページ ([status.m1sk9.dev](https://status.m1sk9.dev)) |

`m1sk9.dev` 本体 (ポートフォリオ) の Worker スクリプトは m1sk9.dev リポジトリから wrangler でデプロイしており，ここではルーティングだけを管理しています．

## 適用

GitHub Actions で自動適用されます．AWS には GitHub の OIDC で入り，長期の認証情報は持ちません．

- **CI** (pull request): `tofu fmt -check`，`tflint`，`tofu validate`，`tofu plan`．Role `tf-plan` (state の読み取りと lock) と，読み取り専用の Cloudflare token を使います．
- **CD** (`main` への push): `tofu plan`，`tofu apply`．environment `terraform` (`main` のみ) で動き，Role `tf-apply` と書き込み用の Cloudflare token を使います．

plan は CI に任せ，手元では実行しません．手元で plan をするには，すべての変数の値と AWS の認証が必要になるためです．書式と構文の確認だけなら，AWS なしで実行できます．

```fish
cd terraform
tofu fmt -check -recursive
tflint
tofu init -backend=false
tofu validate
```

`variables.tf` の変数 (API トークンなど) は GitHub の Secrets に置いています．

| 変数 | Secret | 置き場所 |
|---|---|---|
| `cloudflare_api_token` | `TF_PLAN_CLOUDFLARE_API_TOKEN` (Read のみ) / `TF_APPLY_CLOUDFLARE_API_TOKEN` | repository / environment `terraform` |
| `betteruptime_api_token` | `TF_BETTERUPTIME_API_TOKEN` | repository |
| `github_client_id`，`github_client_secret` | `TF_GH_OAUTH_CLIENT_ID`，`TF_GH_OAUTH_CLIENT_SECRET` | repository |
| `leak_alert_cloudflare_api_token`，`leak_alert_discord_webhook_url` | `TF_LEAK_ALERT_CLOUDFLARE_API_TOKEN`，`TF_LEAK_ALERT_DISCORD_WEBHOOK_URL` | repository |
| `aws_alert_discord_webhook_url` | `TF_AWS_ALERT_DISCORD_WEBHOOK_URL` | repository |
| `k8s_tunnel_secret` | `TF_K8S_TUNNEL_SECRET` | repository |
| `uppies_tunnel_secret` | `TF_UPPIES_TUNNEL_SECRET` | repository |

Cloudflare の token は，plan 用と apply 用で同じ範囲の権限 (Read / Edit) を持たせます．

- Account: Workers Scripts，Workers R2 Storage，Cloudflare Tunnel，Access: Apps and Policies，Access: Organizations, Identity Providers, and Groups，Access: Service Tokens，Account Settings (Web Analytics)
- Zone (`m1sk9.dev`): Zone (Read)，DNS，Zone Settings，Zone WAF，Bot Management，Workers Routes

## 他ディレクトリとの受け渡し

Terraform が発行する値のうち，次のものは手作業で他のディレクトリへ渡しています．

- **heartbeat の URL** (`heartbeat_url_*`): Ansible の vault に格納します．詳細は [`ansible/README.md`](../ansible/README.md) を参照してください．
- **Tunnel トークン・OIDC クライアント** (`k8s_tunnel_token`，`*_oidc_*`): SealedSecret として [`k8s/apps/`](../k8s/apps) 配下に格納します．
- **Grafana MCP 用の service token** (`grafana_mcp_access_*`): 手元の `mise.local.toml` に書きます．詳細は [`docs/RESOURCE.md`](../docs/RESOURCE.md#claude-code-から使う-grafana-mcp) を参照してください．

output は S3 の state から読みます．AWS IAM Identity Center で `TfStateRead` の権限を持つプロファイルにログインしてから実行してください．

```fish
aws sso login --profile <TfStateRead のプロファイル>
cd terraform
AWS_PROFILE=<TfStateRead のプロファイル> tofu init
AWS_PROFILE=<TfStateRead のプロファイル> tofu output -raw <output 名>
```

`k8s_tunnel_token` と `uppies_tunnel_token` は API から読まず，それぞれ `k8s_tunnel_secret` と `uppies_tunnel_secret` から組み立てています．token を取得する API が書き込み権限でしか呼べず，plan を読み取り専用の token で動かしているためです．
