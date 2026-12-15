# aws

OpenTofu ([`terraform/`](../terraform/README.md)) の state を置く AWS の構成を管理します．

## 構成

AWS Organizations の組織に，3 つのアカウントがあります．

| アカウント | 用途 |
|---|---|
| 管理アカウント | 組織，IAM Identity Center，SCP の管理だけに使います．リソースは置きません (SCP が効かないため)． |
| `tfstate` | state のバケットと，GitHub Actions 用の IAM Role を置きます． |
| `uppies` | ステータスページと死活監視の [Uppies](https://github.com/schmayterling/uppies) を動かす Lightsail のインスタンスを置きます． |

- 人のアクセスは IAM Identity Center (organization instance，`ap-northeast-1`) だけです．IAM ユーザーと access key は作りません．
- `tfstate` と `uppies` には root の認証情報がありません (Root access management で一元管理)．
- 予算は組織全体で月 10 USD (Lightsail の最小プランと，余裕を見た額) で，超えそうになるとメールと Discord で通知されます (下の「請求の通知」を参照)．

## ファイル

| パス | 内容 | 適用先 |
|---|---|---|
| [`bootstrap.yaml`](./bootstrap.yaml) | CloudFormation テンプレート．GitHub の OIDC provider，state のバケット，Role `tf-plan` / `tf-apply` | `tfstate` (stack `tfstate-bootstrap`) |
| [`billing-alerts.yaml`](./billing-alerts.yaml) | CloudFormation テンプレート．予算 `monthly-cost` と `uppies-monthly-cost`，予算超過時の Budget Action，Cost Anomaly Detection の即時通知，通知先の SNS topic `billing-alerts` | 管理アカウントの `us-east-1` (stack `billing-alerts`) |
| [`management/scp-tfstate-guardrail.json`](./management/scp-tfstate-guardrail.json) | `tfstate` に付ける SCP | 管理アカウント (Organizations) |
| [`uppies.yaml`](./uppies.yaml) | CloudFormation テンプレート．Uppies を動かす Lightsail のインスタンス (`nano_3_0`，月 5 USD，Debian 13) と，Tailscale への参加 | `uppies` の `ap-northeast-1` (stack `uppies`) |
| [`management/scp-uppies-guardrail.json`](./management/scp-uppies-guardrail.json) | `uppies` に付ける SCP | 管理アカウント (Organizations) |
| [`management/scp-uppies-freeze.json`](./management/scp-uppies-freeze.json) | 予算の超過時に `uppies` へ自動で付ける SCP．Lightsail の新規作成を拒否する | 管理アカウント (Organizations．付与は Budget Action) |
| [`management/permission-set-tfstate-read.json`](./management/permission-set-tfstate-read.json) | permission set `TfStateRead` のインラインポリシー | 管理アカウント (IAM Identity Center) |

### `tf-plan` と `tf-apply`

| Role | 引き受けられる条件 (`sub`，完全一致) | 権限 |
|---|---|---|
| `tf-plan` | `repo:m1sk9/infra:pull_request` | state の読み取り，lock の読み書き，バケットの一覧 |
| `tf-apply` | `repo:m1sk9/infra:environment:terraform` | state の読み書き，lock の読み書き，バケットの一覧 |

- `tf-plan` は平文の機密を含む state を読めます．fork からの PR の workflow は，すべて手動承認制にしています．
- `tf-apply` を引き受けられるのは，environment `terraform` (`main` のみ) の job だけです．
- どちらも IAM の権限を持たないので，GitHub 側の認証情報が漏れても，自分の権限を広げることはできません．

### permission set

| 名前 | 割り当て先 | 用途 |
|---|---|---|
| `ManagementAdmin` | 管理アカウント | 組織の管理 |
| `TfStateAdmin` | `tfstate` | stack の deploy，state の移行，`force-unlock` |
| `TfStateRead` | `tfstate` | 手元での `tofu output` |
| `UppiesAdmin` | `uppies` | Lightsail の stack の deploy．AWS 管理ポリシー `AdministratorAccess` を付け，できることは SCP で絞る |

## 適用

CI/CD では適用しません．Ansible と同じく，手元から手動で適用します．

AWS CLI で IAM Identity Center にログインしてから実行します．

```fish
aws sso login --profile <TfStateAdmin のプロファイル>
aws cloudformation deploy --profile <TfStateAdmin のプロファイル> \
    --stack-name tfstate-bootstrap --template-file aws/bootstrap.yaml \
    --capabilities CAPABILITY_NAMED_IAM
```

- stack には termination protection を付けています．バケットは `DeletionPolicy: Retain` なので，stack を消しても残ります．
- `management/` の JSON は，管理アカウント (`ManagementAdmin`) から AWS CLI で反映します．

```fish
aws organizations update-policy --profile <ManagementAdmin のプロファイル> \
    --policy-id <tfstate-guardrail の ID> --content file://aws/management/scp-tfstate-guardrail.json
aws sso-admin put-inline-policy-to-permission-set --profile <ManagementAdmin のプロファイル> \
    --instance-arn <Identity Center の instance ARN> --permission-set-arn <TfStateRead の ARN> \
    --inline-policy file://aws/management/permission-set-tfstate-read.json
aws sso-admin provision-permission-set --profile <ManagementAdmin のプロファイル> \
    --instance-arn <Identity Center の instance ARN> --permission-set-arn <TfStateRead の ARN> \
    --target-type ALL_PROVISIONED_ACCOUNTS
```

## 請求の通知

予算と Cost Anomaly Detection の通知は，SNS topic `billing-alerts` から Worker `aws-alert` ([`terraform/cloudflare_worker.tf`](../terraform/cloudflare_worker.tf)) を経由して Discord に届きます．予算の通知はメールにも届きます．

- AWS Budgets は同じアカウントの SNS topic にしか通知できないため，この stack だけは管理アカウントに置いています．
- Worker は公開の HTTPS エンドポイント (`aws-alert.<サブドメイン>.workers.dev`) です．`m1sk9.dev` のゾーンに置くと，Bot Fight Mode が AWS からの配信に challenge を返して届かないため，ゾーンの外の workers.dev を使っています．SNS の署名 (SignatureVersion 2)，topic の ARN，送信時刻を確かめてから転送します．
- SNS の購読確認は Worker が自動で行います．そのため，Worker を先に deploy してから stack を deploy します．
- Cost Anomaly Detection の monitor は，AWS がアカウント作成時に作った `Default-Services-Monitor` を使います．影響額が 1 USD 以上の異常を即時に通知します．

```fish
aws cloudformation deploy --profile <ManagementAdmin のプロファイル> --region us-east-1 \
    --stack-name billing-alerts --template-file aws/billing-alerts.yaml \
    --capabilities CAPABILITY_NAMED_IAM \
    --parameter-overrides WebhookEndpoint=https://aws-alert.<サブドメイン>.workers.dev/ \
    UppiesAccountId=<uppies のアカウント ID> FreezePolicyId=<uppies-freeze の ID>
```

予算は 2 つあります．

| 予算 | 対象 | 通知 |
|---|---|---|
| `monthly-cost` | 組織全体．月 10 USD | 実績 80%，予測 100% |
| `uppies-monthly-cost` | `uppies` アカウントだけ．月 10 USD | 実績 50% と 80%，予測 100% |

`uppies-monthly-cost` の実績が 15 USD を超えると，Budget Action が SCP `uppies-freeze` を `uppies` に自動で付け，Lightsail の新規作成を拒否します．既存のインスタンスは止まりません．AWS には使用額の上限がなく，Budget Action が止められるのは EC2 と RDS だけで，Lightsail は対象外のためです．解除するには，管理アカウントから `uppies-freeze` を外します．

- action-enabled の予算は，最初の 2 つまで無料です．この構成では 1 つです．
- 予算の請求データには，数時間から 1 日ほどの遅れがあります．

## SCP (`tfstate-guardrail`)

`tfstate` でできることを，state の保管に必要な範囲に絞っています．

- S3，IAM，STS，CloudFormation と，閲覧系の一部以外のサービスを拒否します．
- `ap-northeast-1` 以外のリージョンを拒否します (グローバルサービスを除く)．
- IAM ユーザー，access key，ログインパスワードの作成を拒否します．
- `TfStateAdmin` 以外が，S3 の公開ブロックを変更することを拒否します．

`tfstate` で別のサービスを使う場合は，先に SCP の `NotAction` に追加してください．

## Uppies のインスタンス

`uppies` アカウントに，Lightsail のインスタンスを 1 つ置きます．

- プランは `nano_3_0` (0.5 GB，2 vCPU，20 GB SSD，転送 1 TB，月 5 USD) です．IPv6 だけのプランは安いものの，GitHub など IPv4 だけのサービスに届かないため選んでいません．
- ファイアウォールは，実質すべて閉じています．公開は Cloudflare Tunnel (外向きの接続)，管理は Tailscale SSH だけなので，開けるポートがありません．ポートを空にすると Lightsail が既定の 22 と 80 を世界に開けるため，到達できない文書用アドレス (`192.0.2.1`) だけを許可する 1 件の規則で閉じています．
- Docker，Uppies，cloudflared，swap は Ansible で入れます．このテンプレートは，マシンの作成と Tailscale への参加だけを行います．
- スナップショット (AutoSnapshot) は付けていません．1 世代ごとにディスク全体が課金される場合，7 世代で月額が予算を超えるおそれがあるためです．バックアップの方法は別に決めます．

deploy の前に，[Tailscale の管理画面](https://login.tailscale.com/admin/settings/keys)で auth key を作ります．Reusable と Ephemeral はオフにし，タグ `tag:uppies` を付けます．タグは先に ACL ([`tailscale/policy.hujson`](../tailscale/policy.hujson)) に追加しておく必要があります．

```fish
aws sso login --profile uppies-admin
aws cloudformation deploy --profile uppies-admin --region ap-northeast-1 \
    --stack-name uppies --template-file aws/uppies.yaml \
    --parameter-overrides TailscaleAuthKey=<auth key>
aws cloudformation update-termination-protection --profile uppies-admin --region ap-northeast-1 \
    --stack-name uppies --enable-termination-protection
```

Tailnet Lock が有効なため，参加したノードは署名するまで通信できません．deploy の後に，署名できるノードから `tailscale lock sign <ノードキー>` を実行します．

## SCP (`uppies-guardrail`)

`uppies` でできることを，Lightsail の運用に必要な範囲に絞っています．

- Lightsail，IAM，STS，CloudFormation，KMS (鍵の作成・削除を除く) と，閲覧系の一部以外のサービスを拒否します．Lightsail がインスタンスのディスクの暗号化に KMS を使うため，KMS を許可しています．
- `ap-northeast-1` 以外のリージョンを拒否します (グローバルサービスを除く)．
- IAM ユーザー，access key，ログインパスワードの作成を拒否します．

`uppies` で別のサービスを使う場合は，先に SCP の `NotAction` に追加してください．

## `uppies` アカウントの作成

管理アカウント (`ManagementAdmin`) から AWS CLI で作ります．メールアドレスは組織内で一意であり，受信できる必要があります．

```fish
aws organizations create-account --profile <ManagementAdmin のプロファイル> \
    --account-name uppies.m1sk9.dev --email <root 用のメールアドレス>
aws organizations create-policy --profile <ManagementAdmin のプロファイル> \
    --type SERVICE_CONTROL_POLICY --name uppies-guardrail --description "uppies guardrail" \
    --content file://aws/management/scp-uppies-guardrail.json
aws organizations attach-policy --profile <ManagementAdmin のプロファイル> \
    --policy-id <uppies-guardrail の ID> --target-id <uppies のアカウント ID>
aws organizations create-policy --profile <ManagementAdmin のプロファイル> \
    --type SERVICE_CONTROL_POLICY --name uppies-freeze --description "uppies freeze (attached by Budget Action)" \
    --content file://aws/management/scp-uppies-freeze.json
```

`uppies-freeze` は，作るだけで付けません．予算の超過時に，Budget Action が自動で付けます．

続けて，次の作業を手元で行います．

1. IAM Identity Center で permission set `UppiesAdmin` (`AdministratorAccess`) を作り，`uppies` に割り当てます．
2. `tfstate` と同じ手順で，root の認証情報を削除します．
3. `billing-alerts` の stack を再 deploy します (組織全体の予算の変更と，`uppies` の予算と Budget Action の追加)．`UppiesAccountId` と `FreezePolicyId` を渡します (「請求の通知」のコマンドを参照)．
