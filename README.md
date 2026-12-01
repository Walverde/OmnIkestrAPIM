# OmnIkestrAPIM .
AI-powered autonomous PIM &amp; e-commerce orchestrator (NAS Watcher, AI Vision, Price Monitor &amp; Dashboard)

## Local development

For local development, start the development stack from the repository root:

```bash
docker compose --env-file .env -f docker/docker-compose.yml up -d --build
```

On Linux, the one-time bootstrap can create `data/products`, generate a
permission-restricted `.env` with a random PostgreSQL password, and start the
development containers:

```bash
bash setup.sh
```

The backend and watcher read the product roots from environment configuration. Set `PRODUCT_ROOTS` to a comma-separated list of directories, or keep the default single-root setup with `PRODUCTS_ROOT=/data/products`. The legacy Windows helper remains available as an optional tool, but it is not required for the default flow.

Example environment values:

```bash
export PRODUCT_ROOTS=/data/products,/mnt/nas/products
export WATCH_DIRS=/data/products,/mnt/nas/products
export PUID=1000
export PGID=1000
export UVICORN_PROXY_HEADERS=true
export FORWARDED_ALLOW_IPS=172.20.0.5
```

For deployments behind a reverse proxy, set `FORWARDED_ALLOW_IPS` to the proxy
source IP(s) or trusted network in the container network. Keep it restricted to
trusted proxies; do not use `*` on an exposed deployment. `UVICORN_PROXY_HEADERS`
can be set to `false` to ignore forwarded headers. The backend uses these
settings in both Compose deployments.

After startup, sign in at [http://localhost:8000/login](http://localhost:8000/login) using `OMNIKESTRAPIM_ADMIN_PASSWORD` from the generated `.env`; then visit [http://localhost:8000/settings](http://localhost:8000/settings) to review the indexed catalog. The development stack mounts product files into the backend and watcher containers.

The API indexes product folders and their files in PostgreSQL. Available routes include:

* `GET /api/products` — list the indexed catalog.
* `POST /api/products/scan` — rescan the selected directory and reconcile the index.
* `POST /api/products/scan?force_cleanup=true` — explicitly remove stale index rows when product roots are intentionally empty. This never deletes product files; the dashboard asks for confirmation.
* `GET /api/products/events` — read persisted watcher events.
* `GET /api/health` — check API availability.
* `GET /metrics` — Prometheus metrics, available without browser login.

Product event history and the catalog index are stored in PostgreSQL's persistent `postgres_data` volume. The backend applies Alembic migrations at startup. The default database credentials are for local development only; set `POSTGRES_DB`, `POSTGRES_USER`, and `POSTGRES_PASSWORD` in the environment before deployment.

The application requires all three security values at startup: `OMNIKESTRAPIM_ADMIN_PASSWORD` (at least 12 characters) for the administrator login, `OMNIKESTRAPIM_SESSION_SECRET` (at least 32 characters) for signed, eight-hour `HttpOnly`/`SameSite=Strict` sessions, and `OMNIKESTRAPIM_API_KEY` (at least 32 characters) for the watcher service. Sessions are tracked server-side and revoked on logout; login is rate-limited to five failed attempts per client address in a 15-minute window. The Linux setup script and Windows `start-local.ps1` generate these values in `.env`; retrieve the initial admin password from that file. Browser API access requires a logged-in session, while the API key is accepted for watcher event ingestion and periodic catalog reconciliation. The current single-admin authorization is limited to the `default` workspace; other workspace IDs are rejected rather than trusted from request parameters. Missing security configuration prevents backend startup.

For production, set `OMNIKESTRAPIM_COOKIE_SECURE=true` and serve the application over HTTPS. The development setup opts out of the Secure-cookie flag for local HTTP use. Do not expose the application to the internet without HTTPS and a reviewed deployment configuration. If saved product roots no longer match the configured allowlist, the backend starts in setup mode, displays a warning, and skips startup reconciliation until a permitted root is selected. The Windows folder picker requires Docker Desktop and PowerShell on the host; the development setup is intended for local use.

New Mercado Livre listings include the product UUID as `seller_custom_field`. If the connection drops during `POST /items`, the backend looks for exactly one listing with that marker and verifies the returned item before linking it. Missing, multiple, or unverifiable matches remain `reconciliation_required`; automatic retries are stopped to avoid duplicate listings. Worker restarts with no known remote ID also require manual reconciliation. Check the Mercado Livre account, then call `POST /api/marketplaces/jobs/{job_id}/reconcile` with either `{"item_id":"<ID externo>"}` to link the found listing or `{"confirmed_not_published":true}` only after verifying no listing was created.

The backend writes application logs as JSON to stdout. Migration `0006_auth_session_security` uses 64-bit integer columns for session and login-attempt epochs.

## TrueNAS SCALE

**Opção A — YAML zero-config (uma edição).** Abra
`docker/docker-compose.truenas.zero.yml`, troque `/mnt/SEU_POOL/...` pelo caminho
do dataset de produtos e suba (`docker compose -f docker/docker-compose.truenas.zero.yml up -d`
ou "Install via YAML" no menu Apps). Senhas, chave de API e segredo de sessão são
gerados na primeira subida; a senha inicial do administrador aparece uma vez nos
logs do serviço `init` (`docker compose -f docker/docker-compose.truenas.zero.yml logs init`).

**Opção B — instalador** (datasets ZFS, snapshots no upgrade, backup agendável).
Para uma instalação piloto, execute a partir do checkout no TrueNAS:

```bash
bash scripts/install-truenas.sh
```

O instalador cria os datasets e secrets, protege o `.env`, valida o Compose,
gera os valores de segurança iniciais e inicia backend, banco e watcher.
Use `bash scripts/install-truenas.sh --upgrade` para criar snapshots ZFS antes
da atualização quando os datasets forem ZFS. O script `--uninstall` remove os
containers sem apagar dados. O Mercado Livre pode ser habilitado separadamente
com `docker-compose.marketplace.yml`.

Para backup e restauração lógica do PostgreSQL:

```bash
bash scripts/backup-truenas.sh
bash scripts/restore-truenas.sh /caminho/para/backup.dump
```

For the initial TrueNAS SCALE 25.10 Docker Compose deployment, use the production
Compose file and follow the dataset, image publishing, permissions, and security
steps in [the TrueNAS installation guide](docs/deployment/truenas-scale-25.10.md).
Do not use the development Compose file directly on production data.

The GitHub Actions publishing workflow builds the backend and watcher images
for pushes to `main` (updating the mutable `latest` tags) and SemVer tags
(`vMAJOR.MINOR.PATCH`). The TrueNAS Compose currently consumes `latest`; use
version-pinned image tags when reproducible deployments are preferred. GHCR
access on TrueNAS may require a package-read PAT; never store the token in the
Compose file or repository. The publishing workflow
[completed successfully](https://github.com/Walverde/OmnIkestrAPIM/actions/runs/42518491139),
and the initial integrated TrueNAS stack (`db`, `backend`, and `watcher`) was
brought up successfully on 08/11/2026.

On first access to `http://localhost:8000`, the setup wizard lets you choose or
create a product folder inside the mounted product volume. The selection is
stored in PostgreSQL and restored on the next backend start. It cannot mount
arbitrary host folders; Docker/TrueNAS must mount those folders into the
container first. A saved selection in the database takes precedence over the
bootstrap environment default; use the settings screen or update the saved
configuration to change it later.
