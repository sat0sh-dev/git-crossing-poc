# 社内ネットワークへの持ち込み

このリポジトリだけで、Int / Ext Organizationを収容する1台のGitea、
Supplier Gerrit、Observer、コンテナ化したGitea Actions runnerと、
初期ユーザー・Team・Private製品リポジトリ・metadata／integrationリポジトリ・
Gerrit projectを構築します。
実行中に作られる`.env`、`.state/`、`work/`、Podman volumeはGit管理しません。

## 1. 接続可能な社内環境

前提コマンドはPodman、Podman Compose provider、Git、curl、jq、Python 3、repoです。

```bash
git clone <internal-git-url>/git-crossing-poc.git
cd git-crossing-poc
make init
```

`.env`を確認します。別端末のブラウザからアクセスする場合は`POC_HOST`を
PoCホストのDNS名またはIPアドレスに変更します。初回構築後に変更するとGiteaのROOT_URLと
既に登録したrepo manifestが古い値を持つため、初回構築前に決めてください。
既定ではOrganizationとリポジトリを`Private`にします。アクセス境界の検証に必要なため、
`GITEA_ORG_VISIBILITY=private`と`GITEA_REPOSITORY_PRIVATE=true`のまま利用してください。

社内コンテナレジストリを使う場合は、次を社内イメージ名へ変更します。

```text
GITEA_IMAGE=<internal-registry>/gitea:1.24.7-rootless
GERRIT_IMAGE=<internal-registry>/gerrit:3.12.9
OBSERVER_IMAGE=<internal-registry>/git-crossing-observer:0.1
ACT_RUNNER_IMAGE=<internal-registry>/act_runner:0.2.11
ACTIONS_TOOLCHAIN_IMAGE=<internal-registry>/gcc:14
ACTIONS_RUNNER_IMAGE=<internal-registry>/git-crossing-actions-runner:0.1
```

既定の外部取得先はDocker Hubへ集約しています。Proxy／Firewallへ登録する接続先と、
工程ごとの必要性は[外部接続先とホワイトリスト](network-allowlist.md)を参照してください。

```bash
make preflight
make setup
```

GerritのtokenだけはUIで一度作成します。`http://<POC_HOST>:8080`でadminへBecomeし、
SettingsのHTTP Credentialsでtokenを作り、`.env`の`GERRIT_ADMIN_TOKEN`へ設定します。

```bash
./scripts/setup-gerrit.sh
make scenario
```

## 2. 外部レジストリへ接続できない環境

インターネット接続可能な同一CPUアーキテクチャの準備端末で、リポジトリとイメージbundleを用意します。

```bash
make init
make bundle-images
```

次を社内環境へ移送します。

```text
git-crossing-pocリポジトリ
dist/git-crossing-images.tar
dist/git-crossing-images.tar.sha256
```

社内環境でロードし、ビルドとpullを禁止するモードで起動します。

```bash
./scripts/load-images.sh
# .env
OFFLINE_MODE=true
make setup
```

`OFFLINE_MODE=true`では`compose up --no-build`を使います。ObserverのContainerfileにある
Alpine package取得も社内環境では実行されません。

## 自動作成されるもの

- 1名のGitea管理ユーザーと、自社開発者、Gitメンテナー、サプライヤー開発者
- `int-org`／`ext-org` Organization（名称は設定可能）
- 自社開発者はIntのみ、サプライヤー開発者はExtのみ、Gitメンテナーは両方に所属するTeam
- IntだけをreadできるActions botと、コンテナ化したActions runner
- `config/repositories.conf`に定義した製品リポジトリ
- 両OrganizationのPrivateな`manifests`および`handoff-control`リポジトリ
- IntのPrivateな`integration`リポジトリとC++個別／統合workflow
- 共通Supplier baselineと`main`／`supplier/mirror`
- repo `default.xml`
- Gerritの製品projectと初期`main`

初期化スクリプトは同じ構成に対して再実行できます。実データを消して最初から作り直す操作は
自動では行いません。Podman named volumeを削除する場合は、データ消去を伴うため別途判断してください。
