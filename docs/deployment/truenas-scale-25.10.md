# Implantação no TrueNAS SCALE

O deploy usa Docker Compose, não o menu Apps do TrueNAS.

## Pré-requisitos

- Docker Compose v2.
- Execução como root no shell do TrueNAS.
- Datasets ZFS recomendados para banco, produtos e backups.
- UID/GID `568:568` com gravação no dataset de produtos.

## Opção A — YAML zero-config

Use `docker/docker-compose.truenas.zero.yml` quando quiser subir sem preparar
pastas, arquivos de secret nem variáveis.

1. Edite **uma** linha do arquivo: `x-products-path`, apontando para o dataset
   existente com as pastas dos anúncios (ex.: `/mnt/meupool/Anuncios`).
2. Suba, pela shell ou colando o YAML em Apps > Discover Apps > ⋮ > Install via YAML:

```bash
docker compose -f docker/docker-compose.truenas.zero.yml up -d
docker compose -f docker/docker-compose.truenas.zero.yml logs init
```

O serviço `init` roda uma vez e gera, no volume `omnikestr_config`, a senha do
Postgres, a chave de API, o segredo de sessão e a senha do administrador. Os
valores nunca são sobrescritos. A **senha inicial do administrador** é impressa
uma única vez nos logs do `init`; anote-a (ela fica em `/config/admin_password`
dentro do volume).

Comportamento e limites:

- Se a pasta de produtos pertencer a `root`, o `init` a entrega ao UID/GID
  `568` (sem recursão). Pastas de outros donos ou com ACL não são alteradas.
  Se o backend não gravar `product.yaml`, ajuste a ACL do dataset.
- Banco e configuração ficam em volumes nomeados (`omnikestr_db` e
  `omnikestr_config`), no armazenamento do Docker do TrueNAS. **Nunca apague um
  sem o outro**: a senha do banco só é definida quando o banco é criado.
- Os segredos ficam em texto puro nesse volume (o mesmo nível de proteção do
  `docker/.env` da Opção B).
- Sem `scripts/install-truenas.sh`, não há snapshots ZFS automáticos. Use o
  backup lógico abaixo e as tarefas de snapshot do TrueNAS no dataset de produtos.
- O Mercado Livre não está incluído; use a Opção B com `--with-marketplace`.

Backup e restauração nesta opção (pela shell, a partir do checkout):

```bash
export COMPOSE_MAIN_FILE=docker/docker-compose.truenas.zero.yml
BACKUP_DIR=/mnt/<pool>/backups bash scripts/backup-truenas.sh
BACKUP_DIR=/mnt/<pool>/backups bash scripts/restore-truenas.sh /mnt/<pool>/backups/<arquivo>.dump
```

Essas variáveis valem para uma subida feita pela shell com o projeto `omnikestr`.
Se você instalou colando o YAML na UI do TrueNAS, o nome do projeto e dos
containers pode ser outro; use `docker exec` no container do banco.

## Opção B — Instalador

No checkout:

```bash
bash scripts/install-truenas.sh
bash scripts/install-truenas.sh --yes
bash scripts/install-truenas.sh --apps-root /mnt/meupool
bash scripts/install-truenas.sh --proxy-ip 192.168.100.10
bash scripts/install-truenas.sh --with-marketplace
```

`--yes` desativa prompts. Sem `--apps-root`, o instalador usa o único pool de
dados detectado (ignora `boot-pool`); com mais de um pool, pergunte ou informe
`--apps-root`. `--proxy-ip` define a origem confiável do proxy.
Mercado Livre é opcional e só cria seus secrets com `--with-marketplace`; sem
terminal, informe `MELI_CLIENT_ID` e `MELI_CLIENT_SECRET` no ambiente ou
preencha depois os arquivos em `secrets/` e reinicie o backend. A opção
`--with-marketplace` fica gravada no `.env` e vale nas execuções seguintes.

Crie o dataset de produtos manualmente ou deixe o instalador criar no ZFS
detectado. Se a pasta pertencer a `root`, o instalador a entrega ao UID/GID
`568` (sem recursão). Ajuste a ACL quando necessário e confirme:

```bash
setpriv --reuid=568 --regid=568 --clear-groups test -w /mnt/<pool>/OmnIkestrAPIM-Products
```

## Verificação

```bash
curl -fsS http://127.0.0.1:8000/api/health
curl -i http://127.0.0.1:8000/api/ready
docker compose --env-file docker/.env -f docker/docker-compose.truenas.yml ps
```

`/api/health` é liveness. `/api/ready` é readiness e devolve `503` sem uma raiz
de produtos montada e gravável.

## Backup e restauração

```bash
bash scripts/backup-truenas.sh
bash scripts/restore-truenas.sh /caminho/para/backup.dump
bash scripts/restore-truenas.sh --yes /caminho/para/backup.dump
```

Os backups são `pg_dump -Fc`, ficam no dataset configurado por `APPS_ROOT` e
mantêm 14 arquivos por padrão (`BACKUP_KEEP`). Agende
`scripts/backup-truenas.sh` em uma tarefa cron do sistema e replique o dataset
de backups para outro pool ou máquina.

## Atualização e rollback

```bash
bash scripts/install-truenas.sh --upgrade
bash scripts/install-truenas.sh --upgrade --skip-snapshot
```

O upgrade cria primeiro um backup lógico e snapshots ZFS dos datasets de banco
e produtos. Use `--skip-snapshot` somente em instalações sem ZFS.

## HTTPS e proxy reverso

Com HTTPS público, defina no `docker/.env`:

```text
OMNIKESTRAPIM_COOKIE_SECURE=true
FORWARDED_ALLOW_IPS=<IP-do-proxy>
UVICORN_PROXY_HEADERS=true
```

Não use `FORWARDED_ALLOW_IPS=*`.

## Mercado Livre

A integração usa `docker/docker-compose.marketplace.yml` e não é necessária para
o funcionamento básico. O instalador cria os arquivos de secret apenas com
`--with-marketplace`.

## Desinstalação

```bash
bash scripts/install-truenas.sh --uninstall
```

A desinstalação remove containers, não apaga banco, produtos ou configuração.
