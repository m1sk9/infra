# k8s

k3s クラスタ (server: s2，agent: s1) で動かすワークロードのマニフェストを管理します．ArgoCD が `main` の [`apps/`](./apps) 配下をすべて同期します．

## 構成

- [`bootstrap/root.yaml`](./bootstrap/root.yaml): `AppProject` と `ApplicationSet` です．最初に一度だけ適用するもので，CD には含めていません ([`ansible/`](../ansible/README.md#k3s) の `k8s.yml` が ArgoCD と一緒に導入します)．
- [`bootstrap/sealed-secrets-cert.pem`](./bootstrap/sealed-secrets-cert.pem): Sealed Secrets の公開鍵です．
- `apps/<name>/`: 1 ディレクトリが 1 つの ArgoCD Application になり，`<name>` という namespace にデプロイされます．同期は自動で，`prune` と `selfHeal` を有効にしています．

| アプリ | 内容 |
|---|---|
| `argocd` | ArgoCD 自身．導入後は自分自身をこのディレクトリから管理する (application controller のメトリクスは ServiceMonitor で Prometheus が収集する) |
| `sealed-secrets` | Sealed Secrets コントローラー |
| `cloudflared` | Cloudflare Tunnel (ArgoCD / Grafana / Otterwiki / Volans の入口) |
| `monitoring` | kube-prometheus-stack (Prometheus，Grafana，node-exporter) |
| `loki` | ログの保存 |
| `alloy` | ログの収集 |
| `blackbox-exporter` | 自宅回線の外形監視．HGW と Cloudflare / Google への ICMP，TCP の接続確立時間 (NTT 東日本の NGN 内の DNS と pixiv の画像サーバーを含む)，HTTP の応答時間，1 MB のダウンロード時間を IPv4 / IPv6 別々に計測する．ゲームサーバー (FF14) も `group: game` を付けて計測し，Internet Connectivity からは外している |
| `babyrite`，`chime`，`honeypot`，`pythia` | 自作の Discord bot |
| `otterwiki` | セルフホストの Wiki．[Otterwiki](https://github.com/redimp/otterwiki) で，ページは Git リポジトリ，ユーザー情報は SQLite に保存する．閲覧は公開で，編集は管理者が承認したアカウントだけ |
| `volans` | 個人用のビューア ([Volans](https://github.com/m1sk9/Volans))．Cloudflare Access (Passkey) の内側だけで使う |

## サービスの追加

サービスを追加するときは，`apps/` にディレクトリを追加します．各ディレクトリは Helm chart です．

- **外部の chart を使う場合**: umbrella chart にします．`Chart.yaml` の `dependencies` に chart を書き，上書きする値を `values.yaml` に書きます．`Chart.lock` はコミットし，`charts/` は git-ignore しています．
- **自作のワークロードの場合**: マニフェストを `templates/` に置きます．イメージは `deployment.yaml` の `image` に `<repository>:<tag>` の形で直接書き，Renovate が更新します．設定ファイル (`config.toml` など) はディレクトリ直下に置き，`.Files.Get` で ConfigMap に読み込みます．ConfigMap は `subPath` でマウントしており，更新しても Pod に反映されないため，Deployment に `checksum/config` アノテーションを付けて Pod を入れ替えます．

CI (pull request) では，各 chart に対して `helm dependency update`，`helm lint`，`helm template` を実行します．手元では次のように確認できます．

```fish
helm dependency update apps/<name>
helm lint apps/<name>
helm template <name> apps/<name> --namespace <name>
```

## シークレット

シークレットは Sealed Secrets で暗号化してから `templates/` にコミットします．スコープは strict (デフォルト) なので，namespace はアプリのディレクトリ名と一致させます．

```fish
kubectl create secret generic <secret 名> --namespace <name> \
  --from-literal=KEY=value --dry-run=client -o yaml \
  | kubeseal --cert bootstrap/sealed-secrets-cert.pem --format yaml \
  > apps/<name>/templates/sealedsecret.yaml
```

暗号化に使う秘密鍵はクラスタ内にしかなく，s2 のバックアップに含めています ([`ansible/README.md`](../ansible/README.md#バックアップ))．秘密鍵を失うと，Git 上の SealedSecret はすべて復号できなくなります．

## Grafana の設定

`apps/monitoring/` では，自作のダッシュボードとアラート関連の設定をすべてコードで管理しています．`templates/` が，ディレクトリ内のファイルを ConfigMap にして，Grafana の sidecar に読み込ませます．

| 置き場所 | 内容 | 読み込み |
|---|---|---|
| `dashboards/<フォルダ>/*.json` | 自作のダッシュボード (chime，cpu-cooling，game-servers，honeypot，internet-connectivity，pythia)．`<フォルダ>` が Grafana のフォルダ名になる | `grafana_dashboard` ラベルの ConfigMap |
| `alerting/rules.yaml` | アラートルール | `grafana_alert` ラベルの ConfigMap |
| `alerting/contactpoints.yaml` | Contact point (`discord-alerts`) | 同上 |
| `alerting/policies.yaml` | Notification policy | 同上 |

管理しているダッシュボードは次のとおりです．

| ダッシュボード | uid | 管理 | データソース | 内容 |
|---|---|---|---|---|
| Chime / Polling | `chime-polling` | `dashboards/bots/chime-polling.json` | Loki | chime のポーリング件数・失敗数・転送数，WARN / ERROR ログ |
| CPU Cooling (s1, s2) | `cpu-cooling-s1-s2` | `dashboards/infrastructure/cpu-cooling-s1-s2.json` | Prometheus | CPU 使用率，コア温度，thermal throttle，`temp_max` までの余裕 |
| Game Servers | `game-servers` | `dashboards/infrastructure/game-servers.json` | Prometheus | ゲームサーバー (FF14) への TCP の接続確立時間，ICMP RTT，0.5 秒を超えた回数，失敗率．WARP を通さない s2 からの計測 |
| Internet Connectivity | `internet-connectivity` | `dashboards/infrastructure/internet-connectivity.json` | Prometheus | 自宅回線の ICMP RTT，1 MB のダウンロード速度，TCP の接続確立時間と 0.5 秒を超えた回数，HTTP の応答時間，失敗したプローブ (IPv4 / IPv6 別) |
| HoneyPot / Detections | `honeypot-detections` | `dashboards/bots/honeypot-detections.json` | Loki | 検知関連イベント，ログ量 (レベル別・モジュール別)，WARN / ERROR ログ |
| Pythia / LLM Usage | `pythia-llm` | `dashboards/bots/pythia-llm.json` | Loki | クレジット消費，トークン数，応答レイテンシ，WARN / ERROR ログ |
| Kubernetes / ...，Node Exporter / ...，Prometheus / Overview，CoreDNS，Grafana Overview | chart が採番 | kube-prometheus-stack (chart 同梱) | Prometheus | k8s とノードの標準ダッシュボード |

- 同梱のダッシュボードは，`values.yaml` と chart のバージョンで決まります．このリポジトリに JSON は置きません．
- フォルダは `Bots` (chime，honeypot，pythia)，`Infrastructure` (cpu-cooling，game-servers，internet-connectivity)，`Kubernetes` (同梱のダッシュボード) です．フォルダは `grafana_folder` アノテーションで決めます．自作のものは `templates/` がディレクトリ名から付け，同梱のものは `values.yaml` の `sidecar.dashboards.annotations` で付けます．
- Contact point の webhook URL は `grafana-discord` Secret (`DISCORD_WEBHOOK_URL`) から環境変数で渡します．Secret の作り方は[シークレット](#シークレット)のとおりです．
- パネルを PNG に書き出すため，Grafana Image Renderer を別の Pod として s2 で動かしています (`values.yaml` の `grafana.imageRenderer`)．Grafana と Renderer が使う認証 token は `grafana-image-renderer` Secret (`token`) にあります．chart が自動で作る token は Helm の `lookup` に頼っていて，ArgoCD では同期のたびに作り直されるため使っていません．イメージのバージョンは Renovate が更新します．
管理しているアラートルールは次のとおりです．すべて `notify: discord` で `discord-alerts` に通知します．

| グループ | ルール | 条件 | severity |
|---|---|---|---|
| node | Node CPU high / RAM high / CPU temperature high | CPU・RAM 90% 超，コア温度 80C 以上が 5m 続く | warning |
| workload | Deployment unavailable | 利用可能な replica が足りない状態が 5m 続く | critical |
| workload | StatefulSet or DaemonSet unavailable | 準備できていない Pod が 5m 続く | critical |
| workload | Container restarting repeatedly | 15m に 3 回以上再起動 | warning |
| workload | Container OOMKilled | 再起動の原因が OOMKilled | warning |
| workload | Pod cannot start | `ImagePullBackOff` など，または Pending / Failed が 10m 続く | warning |
| cluster | Node NotReady | Ready でない状態が 3m 続く | critical |
| cluster | Scrape target down | 主要な Prometheus target が 5m down | warning |
| capacity | Node disk space low | `/` の空きが 15% 未満で 10m 続く | warning |
| capacity | PVC space low | PVC の空きが 15% 未満で 10m 続く | warning |
| logs | Bot logged an error | babyrite・chime・honeypot・pythia の ERROR ログが 1h に 1 行以上 (HTTP 402 と babyrite の `ContentInvalid` を除く) | warning |
| argocd | ArgoCD application out of sync | `sync_status` が Synced でない状態が 15m 続く | warning |
| argocd | ArgoCD application unhealthy | `health_status` が Degraded または Missing の状態が 10m 続く | warning |
| pythia | Pythia credits exhausted (HTTP 402) | OpenRouter のクレジット切れ | critical |
| chime | chime keeps failing to poll | 1 つのソースで 30m に 4 回超のポーリング失敗 | warning |

- ルールは `notify: discord` ラベルを付けると Discord に通知されます．ラベルのないアラートは，policy の root (`empty`) に流れて通知されません．
- プロビジョニングされたリソースは UI で編集も削除もできません．変更は PR で行います．手順は [`docs/RESOURCE.md`](../docs/RESOURCE.md#grafana) にあります．
- Loki の Datasource uid は，ダッシュボードとルールが参照しているため `values.yaml` で固定しています．

## 配置

ノードには `m1sk9.dev/pool` ラベルを付けています．ラベルは k3s の設定の `node-label` で付けるので，ノードを作り直しても消えません．`node-role.kubernetes.io/` 接頭辞は，kubelet が自分自身に設定できない場合があるため使っていません．

| ノード | ラベル | ワークロード |
|---|---|---|
| s1 | `m1sk9.dev/pool=apps` | babyrite，chime，honeypot，pythia，Otterwiki |
| s2 | `m1sk9.dev/pool=observability` | Prometheus，Grafana，Grafana Image Renderer，Loki，blackbox-exporter，Volans |

- ワークロードは，このラベルを使って `nodeSelector` で固定します．
- Discord bot は s1 に固定しています (preferred ではありません)．s1 が切り離されたまま生きていると，s2 に再スケジュールされた Pod が旧 Pod と並んで動いてしまうためです．同じ理由で `strategy: Recreate` にしています．同じトークンでログインした 2 つのインスタンスは，すべてのメッセージに二重に返信します．
- Otterwiki も s1 に固定しています．データを置く `local-path` の PVC が s1 のディスクにあるためです．Git リポジトリと SQLite を 2 つのインスタンスが同時に書かないよう `strategy: Recreate` にしています．
- Volans は s2 に固定しています．読み込むファイルと `local-path` の PVC が s2 のディスクにあるためです．SQLite を使うので，これも `strategy: Recreate` です．平文の HTTP で待ち受けますが，cloudflared も s2 にあるので，通信はノードの外に出ません．
- メトリクスとログの収集は DaemonSet で，`nodeSelector` を付けずに両ノードで動かします．
- blackbox-exporter は `hostNetwork` で動かします．Pod ネットワーク (flannel) は IPv4 だけで，Pod の中からは IPv6 を測れないためです．ホストのポート 9115 を使うので，古い Pod を先に止めるよう `maxSurge: 0` / `maxUnavailable: 1` にしています．
- ArgoCD と cloudflared は，k3s が自動で付ける `node-role.kubernetes.io/control-plane` で k3s server (s2) に固定します．s1 の OS を再インストールしている間も止まらないようにするためです．
- taint は使っていません．

## ストレージ

PVC には k3s デフォルトの `local-path` プロビジョナーを使います．データはノードのディスクに置かれ，PVC は Pod を固定したノードから動きません．

Prometheus と Loki の PVC はバックアップしていません．メトリクスとログだけで，失っても収集し直せるためです．

Otterwiki の PVC (`otterwiki-data`) は，Wiki の本文 (Git リポジトリ) とユーザー情報 (SQLite) なのでバックアップしています．手順は [`ansible/`](../ansible/README.md#otterwiki) を参照してください．

Volans が読むファイルは PVC ではなく，s2 の `/srv/volans/library` を `hostPath` で読み取り専用にマウントしています．PVC に置くと，ArgoCD の `prune` でアプリと一緒に消えるためです．ディレクトリは [`ansible/`](../ansible/README.md) の `volans.yml` で作ります．PVC (`volans-data`) にあるのは索引・表紙・閲覧位置だけなので，どちらもバックアップしていません．

## アクセス

- Prometheus や Loki など，クラスタ内でしか使わないコンポーネントには Tailscale 経由でのみアクセスできます．
- Otterwiki (`wiki.m1sk9.dev`) は Cloudflare Tunnel で公開しており，Access は掛けていません．閲覧は誰でもでき，編集は Otterwiki のログインが必要です．新規登録は閉じています (`DISABLE_REGISTRATION`)．Tunnel と DNS は [`terraform/`](../terraform/README.md) で管理しています．
- ArgoCD (`argocd.m1sk9.dev`) と Grafana (`grafana.m1sk9.dev`) は他の管理者も使います．そのため Cloudflare Tunnel を通し，Cloudflare Access (Passkey) で保護しています．さらに各アプリは Access を OIDC プロバイダーとして使い，ログインしたメールアドレスからロールを決めています．Tunnel と Access は [`terraform/`](../terraform/README.md) で管理しています．
- Volans (`volans.m1sk9.dev`) は Cloudflare Access で `me@m1sk9.dev` の Passkey だけを許可しています．policy は ArgoCD / Grafana の管理者用とは別です．次の 2 つで，Access を通らない経路も塞いでいます．
  - Volans 自身が，すべてのリクエストで Access の token を検証します (`/healthz` を除く)．`VOLANS_ACCESS_AUD` は Terraform の出力 `volans_access_aud` です．Access の Application を作り直すと値が変わり，書き換えるまで全員が 403 になります．
  - NetworkPolicy で，cloudflared の Pod からの接続だけを許可します．
