# Int integration build

Int Organizationの3製品リポジトリを固定revisionで取得し、個別テストと統合テストを
実行するGitea Actions用リポジトリです。

Workflowはビルド時に次の2種類のmanifestを生成してログへ表示します。

- `build/build-manifest.json`: compiler、integration commit、各component commit、テスト結果
- `build/manifest.xml`: `repo`コマンドで利用できる、各componentのcommit固定manifest

ローカルで試す場合は、認証情報を環境変数へ設定して実行します。

```bash
CI_GITEA_USER=actions-bot \
CI_GITEA_PASSWORD=... \
CI_GITEA_ORG=int-org \
GITEA_INTERNAL_URL=http://localhost:3000 \
./ci/checkout-components.sh
make test
python3 ci/generate-integration-manifest.py
```
