# 外部接続先とホワイトリスト

コンテナイメージの取得元はDocker Hubへ集約しています。

```text
docker.io/gitea/gitea:1.24.7-rootless
docker.io/gitea/act_runner:0.2.11
docker.io/gerritcodereview/gerrit:3.12.9
docker.io/library/python:3.12-alpine
docker.io/library/gcc:14
```

## 通常構築に必要な接続先

| 接続先 | 用途 | 必要になる工程 |
| --- | --- | --- |
| `registry-1.docker.io:443` | Docker Hub Registry API | image pull/build |
| `auth.docker.io:443` | Docker Hub token取得 | image pull/build |
| `production.cloudflare.docker.com:443` | Docker Hub image layer配信 | 環境によりimage pull/build |
| `dl-cdn.alpinelinux.org:443` | Observer内のGit導入 | Observer image初回build |
| `gerrit.googlesource.com:443` | repo本体の初回取得 | 初回`repo init` |

Docker Hubの配信先は契約、Proxy、ミラー構成により変わることがあります。社内の標準Docker Hub
ProxyまたはPull-through cacheがある場合は、個別CDNを直接許可するよりProxyへ集約してください。

## 実行段階ごとの整理

- `make setup`: Gitea、Gerrit、Observer、Actions runner/toolchainのためDocker Hubと
  Alpine package repositoryを使用する可能性があります。
- `make scenario`: repo本体が未導入なら`gerrit.googlesource.com`を使用します。
- 構築済みコンテナの日常起動、Git操作、Observer閲覧: 外部接続は不要です。
- Gitea Actions: workflowはshellだけで構成し、外部Actionを`uses`しないため、
  構築後はGitHubなどのAction取得先へ接続しません。

## 外部接続をなくす方法

インターネット接続可能な準備端末で以下を実行します。

```bash
make bundle-images
```

社内環境でbundleをロードし、`.env`へ`OFFLINE_MODE=true`を設定すると、Podman Composeは
pull/buildを行いません。`repo init`まで完全閉域にするには、repo本体も社内Gitへミラーし、
次のいずれかで取得先を指定します。

```bash
export REPO_URL=https://<internal-git>/tools/git-repo
# または
repo init --repo-url=https://<internal-git>/tools/git-repo ...
```

`handoff-control/schema/manifest.schema.json`内のJSON Schema URLと、フロントエンド内のSVG
namespace URLは識別子であり、アプリケーションが外部へ取得しに行くURLではありません。
