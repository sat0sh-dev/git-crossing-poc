# Generated repo manifest

`default.xml` is generated during `scripts/setup.sh` from:

- `config/repositories.conf`
- `POC_HOST`, `GITEA_HTTP_PORT`, and `INT_GITEA_ORG` in `.env`

The generated file is committed to the Int and Ext `manifests` repositories.
Do not maintain a second repository list in this directory.
