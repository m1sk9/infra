# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

The documentation for this repository is generally written in Japanese. Comments and CLAUDE.md are written in English.

## Overview

IaC for m1sk9's self-hosted infrastructure. Five independent layers live side by side:

| Directory | What it manages | How it is applied |
|---|---|---|
| `terraform/` | Cloudflare (DNS, Tunnel, Access, Workers, R2, rulesets, zone settings) | OpenTofu with state in S3, CD on merge |
| `aws/` | The OpenTofu state bucket and the GitHub OIDC roles (`tfstate` account), plus the org-level SCP and permission set they rely on | By hand: `aws cloudformation deploy` with the `TfStateAdmin` SSO role |
| `ansible/` | Host-level config on s1 / s2: restic backups, heartbeat timers, k3s bootstrap, the Volans library directory | By hand from the owner's machine on the tailnet; CI only runs `--syntax-check` |
| `k8s/` | Workloads on the k3s cluster (s2 = server, s1 = agent) | ArgoCD syncs `k8s/apps/*` from `main` |
| `tailscale/policy.hujson` | Tailnet ACL | `gitops-acl-action` (test on PR, apply on merge) |

**Merging to `main` is a production deploy for every layer except Ansible** — CD runs `tofu apply` and the ACL apply, and ArgoCD picks up `k8s/` changes. Ansible changes must be applied by hand after merge: CI/CD holds no tailnet access, so a leaked GitHub secret cannot reach the hosts and Tailnet Lock needs no signed CI keys. There is no `paths` gating: every PR runs every CI job.

Hosts are reachable only inside the tailnet (MagicDNS `dev-m1sk9-s1`, `dev-m1sk9-s2`); nothing outside can poll them, so liveness is push-based (systemd timers → Uppies push monitors).

## Documentation

Each top-level directory (`ansible/`, `k8s/`, `tailscale/`, `terraform/`) has its own `README.md`, and the root `README.md` carries a short description of each. **Keep them in sync with every change**: when a change adds, removes, or alters what a directory manages, how it is applied, its required secrets, or its operational procedures, update that directory's `README.md` (and the root summary if the directory's role changes) in the same PR. These READMEs are written in Japanese.

`docs/DEPLOYMENT.md` is the deployment guide (how to deploy applications to k8s) and `docs/RESOURCE.md` covers how to use each infrastructure resource; update them too when a change affects those procedures.

Japanese documents follow these notation rules:

- Use `，` and `．` for punctuation.
- Use half-width parentheses, never full-width `（）`. Put a space before `(` when it follows text, and after `)` when text follows it, but not before punctuation such as `．`, `，` or `:` — e.g. `OpenTofu (state: ...) で管理します．`

## Tooling

All tool versions are pinned in `mise.toml` (`mise install`). Ansible is `pipx:ansible-core` via the uv backend. `lefthook` runs `tofu fmt -check` and `tflint` on commit for `*.tf`.

## Commands

OpenTofu (run in `terraform/`; the directory and the `terraform-*` job names predate the switch from Terraform). Plan runs in CI only: it needs every `TF_VAR_*` and AWS credentials, so locally stop at validate:

```sh
tofu fmt -check -recursive
tflint
tofu init -backend=false && tofu validate
AWS_PROFILE=<TfStateRead profile> tofu output -raw <name>   # after tofu init with the backend
```

Ansible (run from `ansible/` — `ansible.cfg` uses relative paths; `ansible/.vault_pass` must exist even for `--syntax-check`):

```sh
ansible-playbook playbooks/<name>.yml --syntax-check
ansible-playbook playbooks/<name>.yml --check --diff   # the "plan", needs tailnet access
ansible-vault edit inventory/group_vars/all/vault.yml
```

Helm (what CI runs, per chart in `k8s/apps/`):

```sh
helm dependency update k8s/apps/<app>
helm lint k8s/apps/<app>
helm template <app> k8s/apps/<app> --namespace <app>
```

Sealed Secrets (the public cert is committed; secrets are namespace-scoped, so the namespace must equal the app directory name):

```sh
kubeseal --cert k8s/bootstrap/sealed-secrets-cert.pem --format yaml < secret.yaml
```

## Architecture notes

### k8s / ArgoCD

- `k8s/bootstrap/root.yaml` holds the `AppProject` and a git-directory `ApplicationSet`: **each `k8s/apps/<name>/` becomes one Application deployed to namespace `<name>`** with automated prune + selfHeal. Adding a service = adding a directory.
- Every app directory is a Helm chart. Upstream software uses an umbrella chart (`Chart.yaml` `dependencies` + `values.yaml`, with `Chart.lock` committed and `charts/` git-ignored); in-house bots put manifests in `templates/` and load `config.toml` into a ConfigMap via `.Files.Get`. Their `image:` is a literal `<repository>:<tag>` in `templates/deployment.yaml`, which Renovate's `kubernetes` manager scans line by line (`managerFilePatterns` in `.github/renovate.json`); a templated value would not be detected. `Chart.yaml` carries no `appVersion`, since nothing would keep it in sync.
- Placement uses the `m1sk9.dev/pool` node label (`apps` on s1, `observability` on s2), set via k3s config by the `k3s_node_labels` / `k3s_agent` roles. Discord bots are hard-pinned with `nodeSelector` and use `strategy: Recreate` (two instances with one token double-reply). Collectors are DaemonSets without a selector. ArgoCD is pinned to the control-plane node.
- Config mounted with `subPath` doesn't follow ConfigMap updates, so deployments carry a `checksum/config` annotation.
- Ingress is Cloudflare Tunnel (`k8s/apps/cloudflared`, tunnel + hostnames defined in `terraform/cloudflare_tunnel.tf`). traefik and servicelb are disabled. ArgoCD, Grafana and Volans sit behind Cloudflare Access (Volans under its own owner-only policy, and it checks the Access token itself against `volans_access_aud`, copied by hand); Prometheus/Loki are tailnet-only.
- Grafana dashboards (`k8s/apps/monitoring/dashboards/*.json`) and alerting (`alerting/*.yaml`: rules, contact points, policies) are provisioned through the Grafana sidecars from ConfigMaps that `templates/` builds with `.Files.Glob`. Nothing is edited in the UI; the alerting files do not go through the chart's `alerting` values because those are `tpl`-rendered. The Discord webhook URL reaches `contactpoints.yaml` as `${DISCORD_WEBHOOK_URL}` from the `grafana-discord` SealedSecret, and the Loki data source uid is pinned because dashboards and rules reference it.
- Storage is k3s `local-path`, so PVCs are tied to their node. The exception is the Volans library, a read-only `hostPath` on s2 (created by `ansible/playbooks/volans.yml`), because pruning the app would delete a PVC and the files in it.

### Ansible

- Inventory groups: `k3s_servers` (s2), `k3s_agents` (s1). Per-host data lives in `inventory/hosts.yml` and `inventory/host_vars/`.
- Roles are data-driven: `restic_backup` reads `backup_targets` (`sqlite_dbs`, `paths`, `pre_commands`), `heartbeat` reads `heartbeat_targets` (`name`, `url`, `oncalendar`, optional `check_command`). Add entries in vars, not role code. s1's lists are in `group_vars/all/vars.yml`, s2's override in `host_vars/s2.yml` (bot heartbeats run on s2 because that is where `k3s kubectl` works).
- Secrets: raw values in `group_vars/all/vault.yml` as `vault_*`, referenced from `vars.yml`. Heartbeat URLs are OpenTofu outputs copied into the vault by hand (Ansible can't read the state).
- No playbook is in CD; all are run by hand, including `k8s.yml` (s2 bootstrap, incl. one-shot ArgoCD install) and `k8s-agent.yml` (s1 join). `argocd_bootstrap` is gated so re-runs are no-ops — ArgoCD manages itself afterwards via `k8s/apps/argocd`.
- s1 and s2 share one restic repository; s2's backup is offset by 30 min because `forget --prune` takes an exclusive lock.
- `helm_version` in `roles/argocd_bootstrap/defaults/main.yml` must match `helm` in `mise.toml`.

### Terraform

- Flat root module, one file per resource family. Cloudflare account/zone IDs are hard-coded in `main.tf` locals (not secrets).
- State lives in S3 (`backend "s3"` with `use_lockfile`). CI assumes `tf-plan` (state read + lock) and holds a read-only Cloudflare token, because PR workflows run for every same-repo branch including Renovate's; CD's `terraform-apply` runs in the `terraform` environment (main only) with `tf-apply` and the write token. `TF_VAR_*` are set on the plan/apply steps only, never job-wide.
- `k8s_tunnel_token` is assembled from `var.k8s_tunnel_secret` instead of the token data source: that endpoint accepts write permissions only, which the plan token lacks.

### Uppies

- The status page (`status.m1sk9.dev`) and every monitor live in Uppies on a Lightsail host (`aws/uppies.yaml`, `ansible/playbooks/uppies.yml`). They are configured in its admin UI (or API), not in Terraform: Uppies has no provider, so its state is the SQLite file on the host. It is not backed up, by choice: the monitors can be recreated (the status page and ten monitors took one script run), and snapshot billing was never verified.
- The public hostnames go through the `uppies` Cloudflare Tunnel (`terraform/cloudflare_tunnel_uppies.tf`) with `/admin` and `/api` answered 404 at the edge; the admin UI is reached over the tailnet only. `status-next.m1sk9.dev` stays as the push endpoint: the vault's push URLs point at it.
- Nothing outside the host watches Uppies, by choice: Better Stack was retired rather than kept as a watchdog.

### AWS

- Two accounts in a dedicated organization: the management account (no workloads; IAM Identity Center, SCPs) and `tfstate`. People sign in through Identity Center only; `tfstate` has no root credentials (centralized root access management).
- `aws/bootstrap.yaml` is a CloudFormation stack in `tfstate`, deployed by hand. Not OpenTofu, so the bucket does not hold its own state, and not in CD, so `tf-apply` never needs IAM write.
- `aws/billing-alerts.yaml` is the one stack in the management account (us-east-1): Budgets can only publish to an SNS topic in its own account. The topic delivers over HTTPS to the `aws-alert` Worker, which verifies the SNS signature and topic before posting to Discord, and confirms the subscription itself, so the Worker must be live before the stack is deployed.
- `aws/management/` holds the SCP (`tfstate-guardrail`: state services in `ap-northeast-1` only, no IAM users or access keys) and the `TfStateRead` inline policy, applied by hand with the AWS CLI. The SCP's `NotAction` list must grow before `tfstate` can use another service.

## Conventions

- Comments explain constraints and rejected alternatives ("why not"), in English; match that density.
- Required status checks on `main` are pinned to CI job names (`terraform-plan`, `ansible-plan`, …). Renaming a job requires updating the ruleset.
- Renovate manages versions, including a regex manager for `restic_version` in `roles/restic_backup/defaults/main.yml`.
