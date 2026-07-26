# GitHub / Gerrit crossing PoC

Int / Ext GitHubを1台のGitea上の2つのPrivate Organization、
サプライヤ正本をGerritで模擬し、
複数リポジトリのhandoff / returnを確認するPoCです。

このディレクトリはそのまま配布可能なGitリポジトリです。Containerfileだけでなく、
Gitea管理ユーザー、Organization、製品／metadataリポジトリ、baseline、repo manifest、
Gerrit projectの初期設定をスクリプトで再現します。

社内レジストリの利用、別端末からアクセスするホスト名設定、コンテナイメージをtarで
持ち込むオフライン構築については[社内ネットワークへの持ち込み](docs/internal-network.md)を参照してください。
外部接続先は[ホワイトリスト一覧](docs/network-allowlist.md)に工程別で整理しています。

## 構成

| サービス | URL | 役割 |
| --- | --- | --- |
| Gitea | <http://localhost:3000> | Int / Ext Organizationを収容 |
| Int Org | <http://localhost:3000/int-org> | mirror、feature、staging。自社開発者とGitメンテナーが所属 |
| Ext Org | <http://localhost:3000/ext-org> | handoff / return搬送。サプライヤー開発者とGitメンテナーが所属 |
| Supplier Gerrit | <http://localhost:8080> | review / submit済み正本 |
| Git Observer | <http://localhost:8090> | Int Org、Ext Org、Gerritの3面を横断表示 |
| Gitea Actions runner | Gitea管理画面 | C++個別／統合ビルドを実行するコンテナ |

Int / Extのリポジトリは`Private`です。OrganizationのTeam所属によって可視性と
書き込み権限を分けるため、自社開発者からExt、サプライヤー開発者からIntは見えません。
Gitメンテナーだけが両Organizationへアクセスします。

製品リポジトリは次の3つです。

- `platform/frameworks/base`
- `packages/apps/Settings`
- `vendor/nml/demo`

Giteaではリポジトリ名をフラット化し、`repo` manifestの`path`でAOSP風の配置へ戻します。

## 前提

- Podman 5系
- `podman compose`のCompose provider
- Git、curl、jq、Python 3
- `repo` launcher
- コンテナイメージを取得できるネットワーク

`repo version`で`<repo not installed>`と表示されても、launcherがあれば正常です。
初回の`repo init`時にrepo本体が取得されます。

Compose providerが利用するPodman APIソケットは、スクリプトが`poc/.state/`配下で
必要時に起動します。systemdの`podman.socket`を事前起動する必要はありません。

## 初期化

```bash
cd poc
make init
# 必要に応じて.envのPOC_HOST、port、image名を変更
make preflight
make setup
```

`make init`はGit管理外の`.env`を作り、Gitea管理者と3つの役割ユーザーのパスワードを
ランダム生成します。既に`.env`がある場合は値を上書きせず、新しい設定項目だけを補います。
ログイン名とパスワードは`.env`で確認できます。製品リポジトリの目録は
`config/repositories.conf`で一元管理し、repo manifestとObserver設定へ反映されます。

初期化では次を行います。

1. Podman ComposeでGitea、Gerrit、Observer Webアプリを起動
2. Giteaの管理者、役割ユーザー、Int / Ext Organization、Privateリポジトリ、Teamを作成
3. 3製品リポジトリの共通baselineを作成
4. `manifests`と`handoff-control`を作成
5. C++ソース、Gitea Actions workflow、Intの`integration`リポジトリを作成
6. コンテナ化したActions runnerを登録してworkflowを実行

## Gitea ActionsによるC++ビルド

`make setup`にActionsの初期設定も含まれます。次を自動作成します。

- Int Orgだけに所属するread-onlyな`actions-bot`
- 製品3リポジトリのC++17ライブラリ、単体テスト、`.gitea/workflows/build-test.yaml`
- Int OrgのPrivateな`integration`リポジトリ
- Organization Actions secret／variable
- `poc-cpp-runner` Actions runner

各製品workflowは`main`の正確なcommitをcheckoutし、`make test`を実行します。成功後、
`build/build-manifest.json`へrepository、commit、compiler、test結果を記録してActionsログへ
表示します。

統合workflowは製品3リポジトリを取得し、個別ライブラリをビルドして単体テストを実行した後、
3ライブラリをリンクした統合テストを行います。最後に次を生成してActionsログへ表示します。

- `build/build-manifest.json`: integrationと全componentのcommit、compiler、test結果
- `build/manifest.xml`: 全componentをcommit hashで固定した`repo`用manifest

状態確認:

```bash
make actions-status
make actions-verify
```

Actions画面は<http://localhost:3000/int-org/integration/actions>です。

Observerの<http://localhost:8090>で`Git Graph`を開くと、`Actions Results`に製品3件と
integrationの最新workflow結果、run番号、対象branch / commit、終了日時、runner状態を
表示します。選択中製品のIntツリーでは、workflow対象commitがGit mirrorへ取得済みの場合、
そのcommitにも`Actions PASS`などのステータスが付きます。結果はGitea APIからread-onlyで
取得し、各カードからGiteaのrun画面を開けます。`Reload`でActions結果だけを、画面上部の
`Fetch & Refresh`でActions結果と選択リポジトリのGit mirrorを再取得できます。

runner imageは`docker.io/gitea/act_runner:0.2.11`からrunner binaryを、
`docker.io/library/gcc:14`からGCC、Git、Pythonを取り込むmulti-stage buildです。
workflowの`cpp-podman:host`は物理ホストではなく、Podmanで動くrunnerコンテナ内での実行を
意味します。常駐Podman socketをworkflowへ公開しません。workflowは外部Actionを`uses`せず、
GitHubへの接続なしで実行できます。

### Gerritの初回token設定

公式Gerritコンテナは開発用の`DEVELOPMENT_BECOME_ANY_ACCOUNT`認証で起動します。
イメージには開発用`admin`アカウントが用意されています。RESTとGit HTTPで利用するtokenだけは
ブラウザで作成します。

1. <http://localhost:8080>を開く
2. `Sign In`または`Become`から既存の`admin`を選択
3. SettingsのHTTP Credentialsでauthentication tokenを作成
4. `.env`へ設定

```text
GERRIT_ADMIN_USER=admin
GERRIT_ADMIN_TOKEN=<token>
```

続けてGerritプロジェクトと初期正本を作ります。

```bash
./scripts/setup-gerrit.sh
```

## 正常系を一括実行

```bash
./scripts/run-scenario.sh HANDOFF-2026-001 DEMO-001 260718-01
```

内部では以下を順番に実行します。

1. `company-developer.sh`: mirror起点で3リポジトリを変更し、featureをIntへpush
2. `git-maintainer.sh prepare-handoff`: 最新mirror起点へcherry-pickし、Extへ公開
3. `supplier-developer.sh`: Gerritへupload、amend、Code-Review +2、submit、return
4. `git-maintainer.sh accept-return`: manifestを突合し、全件揃ってからmirror更新
5. `verify-scenario.sh`: Int mirror、Ext return、Gerrit mainのhash一致を確認

Gerritへのupload前にsupplier側でamendするため、handoff hashとsubmit済みhashは異なります。
Change-Idは維持されます。

## 個別実行

```bash
./scripts/company-developer.sh DEMO-001
./scripts/git-maintainer.sh prepare-handoff HANDOFF-2026-001 DEMO-001 260718-01
./scripts/supplier-developer.sh HANDOFF-2026-001 nml/to_supplier/260718-01 260718-01
./scripts/git-maintainer.sh accept-return HANDOFF-2026-001 supplier/to_nml/260718-01
```

状態表示と停止:

```bash
./scripts/status.sh
./scripts/down.sh
```

`down.sh`はコンテナを停止しますが、named volumeは削除しません。

## Git Observer

<http://localhost:8090>を開くと、Int / Ext / Gerritを3ペインで比較できます。

初期画面は`Flow Replay`です。操作チュートリアルではなく、現在の実行済みイベントから
選択リポジトリで最も完全なChange-Id系列を選び、次の10段階をread-onlyで再現します。

1. Int Org、Ext Org、Gerritの共通Supplier baseline
2. `repo init` / `repo sync`によるIntからの初回Pullとworkspace作成
3. 自社開発者のfeature push
4. Gitメンテナーのstaging作成
5. Extへのサプライヤー払い出し
6. サプライヤー開発者がExtの規定branchをPull
7. Gerritへのreview upload
8. Gerrit review / submit
9. Extへのレビュー済み成果返却
10. Intのsupplier mirror更新

各ステップでは、実行者、目的、実際の処理に対応するGitコマンド、hashの維持・変更、
3面のbranch pointerスナップショットを表示します。`前へ`、`次へ`、工程番号、
`自動再生`で移動できます。これは保存済みイベントのリプレイであり、画面操作によって
Gitサーバの状態は変更しません。

アクセス境界は、自社開発者がIntのみ、GitメンテナーがIntとExt、サプライヤー開発者が
ExtとGerritです。自社開発者はGerritへ直接アクセスせず、サプライヤー開発者は
Ext-Orgの規定branchを取得してからGerritへreview uploadします。

各工程には情報源を表示します。役割別スクリプトが記録した操作は`イベント実測`、現在の
Git状態から作った開始点は`状態スナップショット`、イベント化されていないPull工程は
役割別スクリプトの処理から生成した`フロー補完`です。

初見向け表示では、最初にInt、Ext、Supplier workspace、Gerritを往復する全体地図を示し、
各工程を`誰が`、`どこから`、`どこへ`、`何をした`の4項目で説明します。Gitコマンド、
branch、hashは折り畳みの`技術詳細`へ置き、用語集から基本用語を確認できます。

上部の`Git Graph`へ切り替えると、Int / Ext / Gerritを縦に積んだ`Tree Lanes`を
最初に表示します。各レーンは左のrootから右のbranch tipへ進む1本のGitツリーです。
分岐、合流、現在のbranch位置を3サーバで同じ向きに比較できます。コミットノードを
選択すると`Commit Details`へ切り替わり、hash、Change-Id、Author、Committerなどを
確認できます。

`Handoff Control`へ切り替えると、最新のHandoff-IDに含まれる3リポジトリを
1つの受入単位として表示します。払い出し、Gerrit Submit、返却、検証、Int反映を
リポジトリ行ごとに比較し、全件が揃った場合だけAtomic Acceptance Gateが開きます。
`欠落ケース · 2/3`は実際のGitサーバやイベントを変更しない表示専用シミュレーションです。
1リポジトリが返却manifestから欠落すると、正常な2件も含めInt反映が`0/3`で停止するため、
Handoff-IDによる部分適用防止の効果を確認できます。

- 製品リポジトリの切り替え
- Int / Ext / Gerritを縦に積み、rootからbranch tipへ左から右に読む`Tree Lanes`
- `Tree Lanes`のコミットを選択して対応する`Commit Details`へ移動
- フィルター中も親子線を切らず、非該当コミットだけを薄くして履歴の文脈を維持
- 全refsとcommit graph相当の時系列表示
- 各ペインに`git log --all --graph --decorate --oneline`のGit Graph表示
- ペインごとに1枚のSVGでrootから全branch tipまでを結ぶ連続Git DAG
- `git log --graph`と同様に、ブランチの分岐・合流・共有親を途切れない線で表示
- カード型ではなく、ブランチレーンとフラットなコミット行を中心にしたGraph表示
- 各サーバの`branch -> commit hash`ポインタ一覧と、各コミットを直接指すbranch/refを表示
- `main`ポインタは星印と専用スタイルで強調
- コミットノードの内円はChange-Id、外円はcommit hashから決まる識別色
- ブランチ線、ref、カード左端は業務工程別の固定色
  （自社開発、払い出し、Gerritレビュー、返却、基準ブランチ、その他）
- Change-Id付きカードのhover/focusで、同じ変更の移動順を方向付き矢印で表示
- 経路ラベルに移動元・移動先と`HASH同一`/`HASH変更`を表示し、カード枠をhash単位で色分け
- Change-Idがないbaselineも、複数サーバに存在する同一hashとして
  `Supplier Gerrit -> Ext -> Int`の同期経路を表示
- 経路説明はGit Graph上に重ねず、上部の専用経路バーへ表示
- 同一Org内の遷移はカードの左側面同士をGraphレーン側で接続
- 矢印先端は線幅に依存しない小型の固定サイズ
- 各コミットに40桁hash、Change-Id、Author、Committerとコピー操作を表示
- Change-Idを同じ色で横断表示
- hash、Author、Committer、ブランチ、Gerrit `refs/changes/*`の確認
- 役割別スクリプトが記録したイベントタイムライン
- allowlist方式のread-only Gitコマンド実行

許可されるコマンド:

```text
git for-each-ref（画面上はbranches）
git log
git show <revision>
git diff <revision-a> <revision-b>
git merge-base <revision-a> <revision-b>
git rev-parse <revision>
```

ObserverはGitea/Gerritの内部volumeを直接解析せず、Int Org、Ext Org、Gerritから
read-onlyのbare mirrorを取得します。`Fetch & Refresh`を押すと3面を再fetchします。

Gerrit tokenを`.env`へ追加した場合は、Observerへ反映するため再作成します。

```bash
source scripts/common.sh
load_env
compose up -d --build observer
```

## manifest

`handoff-control`の`.yaml`はYAML 1.2として有効なJSON表記です。
これにより`yq`やPyYAMLを追加せず、Python標準ライブラリと`jq`で処理できます。

検証だけを行う場合:

```bash
./scripts/validate-manifest.py path/to/HANDOFF-2026-001.yaml
./scripts/validate-manifest.py --return path/to/HANDOFF-2026-001.yaml
```

## PoC上の制約

- GiteaはGitHub rulesets、GitHub Actions、GitHub監査ログの完全な代替ではありません。
- Actionsのbuild manifestはジョブworkspaceに生成してログへ表示します。このPoCでは
  artifact保管やRelease添付までは行いません。
- Int / Extは同じGiteaプロセスと管理ドメインを共有します。このPoCで検証するのは、
  PrivateリポジトリとTeamによるOrganization間のアクセス境界です。
- 認証情報はPoC用です。本番用の値を置かないでください。
- スクリプトは一意ブランチを再利用しません。同じシナリオを再実行する場合は、
  Handoff ID、feature ID、日付連番を新しくしてください。
- partial returnは受信できても、全リポジトリが揃うまでmirrorへ反映しない方針です。

## 参照

- [運用方針](../docs/repo-branch-operation-policy.md)
- [PoC実装計画](../docs/poc-implementation-plan.md)
- [Gitea rootless container documentation](https://docs.gitea.com/1.24/installation/install-with-docker-rootless)
- [Gitea 1.24 Actions quick start](https://docs.gitea.com/1.24/usage/actions/quickstart)
- [Gitea 1.24 act_runner documentation](https://docs.gitea.com/1.24/usage/actions/act-runner)
- [Official Gerrit container](https://gerrit.googlesource.com/docker-gerrit/)
