# aws

OpenTofu ([`terraform/`](../terraform/README.md)) の state を置く AWS の構成を管理します．

## 構成

AWS Organizations の組織に，2 つのアカウントがあります．

| アカウント | 用途 |
|---|---|
| 管理アカウント | 組織，IAM Identity Center，SCP の管理だけに使います．リソースは置きません (SCP が効かないため)． |
| `tfstate` | state のバケットと，GitHub Actions 用の IAM Role を置きます． |

- 人のアクセスは IAM Identity Center (organization instance，`ap-northeast-1`) だけです．IAM ユーザーと access key は作りません．
- `tfstate` には root の認証情報がありません (Root access management で一元管理)．
- 予算は月 1 USD で，超えそうになるとメールで通知されます．

## ファイル

| パス | 内容 | 適用先 |
|---|---|---|
| [`bootstrap.yaml`](./bootstrap.yaml) | CloudFormation テンプレート．GitHub の OIDC provider，state のバケット，Role `tf-plan` / `tf-apply` | `tfstate` (stack `tfstate-bootstrap`) |
| [`management/scp-tfstate-guardrail.json`](./management/scp-tfstate-guardrail.json) | `tfstate` に付ける SCP | 管理アカウント (Organizations) |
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

## SCP (`tfstate-guardrail`)

`tfstate` でできることを，state の保管に必要な範囲に絞っています．

- S3，IAM，STS，CloudFormation と，閲覧系の一部以外のサービスを拒否します．
- `ap-northeast-1` 以外のリージョンを拒否します (グローバルサービスを除く)．
- IAM ユーザー，access key，ログインパスワードの作成を拒否します．
- `TfStateAdmin` 以外が，S3 の公開ブロックを変更することを拒否します．

`tfstate` で別のサービスを使う場合は，先に SCP の `NotAction` に追加してください．
