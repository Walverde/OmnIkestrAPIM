#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
PROJECT_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="$PROJECT_DIR/docker/.env"
ACTION="install"
YES=false
SKIP_SNAPSHOT=false
MARKETPLACE_REQUESTED=false
PROXY_IP=""
APPS_ROOT_ARG=""

usage() {
  cat <<'USAGE'
Uso: install-truenas.sh [opções]
  --yes               não pergunta nada; usa valores detectados ou padrão
  --apps-root PATH    raiz dos datasets (ex.: /mnt/pool); padrão: pool detectado
  --proxy-ip IP       origem confiável do proxy reverso (FORWARDED_ALLOW_IPS)
  --with-marketplace  habilita a integração opcional do Mercado Livre
  --upgrade           backup + snapshots ZFS + pull + up -d
  --skip-snapshot     (com --upgrade) não cria snapshots ZFS
  --uninstall         remove containers; preserva banco, produtos e .env
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --upgrade) ACTION="upgrade" ;;
    --uninstall) ACTION="uninstall" ;;
    --yes) YES=true ;;
    --skip-snapshot) SKIP_SNAPSHOT=true ;;
    --with-marketplace) MARKETPLACE_REQUESTED=true ;;
    --proxy-ip)
      [ $# -ge 2 ] || { echo "--proxy-ip requer um valor" >&2; exit 2; }
      PROXY_IP="$2"; shift ;;
    --proxy-ip=*) PROXY_IP="${1#*=}" ;;
    --apps-root)
      [ $# -ge 2 ] || { echo "--apps-root requer um valor" >&2; exit 2; }
      APPS_ROOT_ARG="$2"; shift ;;
    --apps-root=*) APPS_ROOT_ARG="${1#*=}" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opção desconhecida: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ "$(id -u)" -ne 0 ]; then
  echo "Execute este script como root no TrueNAS." >&2
  exit 1
fi
mkdir -p "$(dirname "$ENV_FILE")"
touch "$ENV_FILE"
chmod 600 "$ENV_FILE"
# shellcheck source=scripts/lib/env.sh
source "$SCRIPT_DIR/lib/env.sh"

if [ "$ACTION" = "uninstall" ]; then
  compose down
  echo "Serviços removidos. Produtos, banco e configuração foram preservados."
  exit 0
fi

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  echo "Docker Compose v2 não está disponível." >&2
  exit 1
fi

read_value() {
  local prompt="$1" default="$2" answer=""
  if [ "$YES" = true ] || [ ! -t 0 ]; then
    printf '%s' "$default"
  else
    read -r -p "$prompt [$default]: " answer
    printf '%s' "${answer:-$default}"
  fi
}

# Imprime /mnt/<pool> quando existe exatamente um pool de dados (ignora boot-pool).
detect_apps_root() {
  command -v zpool >/dev/null 2>&1 || return 0
  local pools=()
  mapfile -t pools < <(zpool list -H -o name 2>/dev/null | grep -vx 'boot-pool' || true)
  if [ "${#pools[@]}" -eq 1 ]; then
    printf '/mnt/%s' "${pools[0]}"
  elif [ "${#pools[@]}" -gt 1 ]; then
    echo "Pools encontrados: ${pools[*]}" >&2
  fi
  return 0
}

if [ -n "$APPS_ROOT_ARG" ]; then
  APPS_ROOT="$APPS_ROOT_ARG"
fi
if [ -z "${APPS_ROOT:-}" ]; then
  detected="$(detect_apps_root)"
  if [ -n "$detected" ]; then
    APPS_ROOT="$(read_value 'Raiz dos datasets (/mnt/...)' "$detected")"
  elif [ "$YES" = true ] || [ ! -t 0 ]; then
    echo "Não foi possível detectar um único pool. Use --apps-root /mnt/<pool>." >&2
    exit 1
  else
    APPS_ROOT="$(read_value 'Raiz dos datasets (/mnt/...)' '/mnt/tank')"
  fi
fi
BIND_IP="${BIND_IP:-$(read_value 'IP de bind' '0.0.0.0')}"
PORT="${OMNIKESTRAPIM_PORT:-8000}"
VERSION="${OMNIKESTRAPIM_VERSION:-latest}"
FORWARD_PROXY="${PROXY_IP:-${FORWARDED_ALLOW_IPS:-127.0.0.1}}"
if [ "$MARKETPLACE_REQUESTED" = true ]; then
  ENABLE_MARKETPLACE=true
fi
ENABLE_MARKETPLACE="${ENABLE_MARKETPLACE:-false}"

if [[ ! "$APPS_ROOT" =~ ^/mnt/[A-Za-z0-9._/-]+$ ]]; then
  echo "APPS_ROOT inválido: $APPS_ROOT" >&2
  exit 1
fi
if [ ! -d "$APPS_ROOT" ]; then
  echo "APPS_ROOT não existe: $APPS_ROOT" >&2
  exit 1
fi
if [[ ! "$BIND_IP" =~ ^[0-9A-Fa-f:.]+$ ]]; then
  echo "BIND_IP inválido: $BIND_IP" >&2
  exit 1
fi
if [[ ! "$FORWARD_PROXY" =~ ^[0-9A-Fa-f:.,/*]+$ ]]; then
  echo "IP do proxy inválido: $FORWARD_PROXY" >&2
  exit 1
fi

set_env APPS_ROOT "$APPS_ROOT"
set_env BIND_IP "$BIND_IP"
set_env OMNIKESTRAPIM_PORT "$PORT"
set_env OMNIKESTRAPIM_VERSION "$VERSION"
set_env OMNIKESTRAPIM_COOKIE_SECURE "${OMNIKESTRAPIM_COOKIE_SECURE:-false}"
set_env UVICORN_PROXY_HEADERS true
set_env FORWARDED_ALLOW_IPS "$FORWARD_PROXY"
set_env ENABLE_MARKETPLACE "$ENABLE_MARKETPLACE"

APP_DIR="$APPS_ROOT/OmnIkestrAPIM"
PRODUCT_DIR="$APPS_ROOT/OmnIkestrAPIM-Products"

ROOT_DS=""
if command -v zfs >/dev/null 2>&1; then
  ROOT_DS="$(zfs list -H -o name "$APPS_ROOT" 2>/dev/null)" || ROOT_DS=""
fi
if [ -n "$ROOT_DS" ]; then
  zfs create -p -o recordsize=16K "$ROOT_DS/OmnIkestrAPIM/postgres" 2>/dev/null || true
  zfs create -p "$ROOT_DS/OmnIkestrAPIM-Products" 2>/dev/null || true
else
  echo "AVISO: APPS_ROOT não é um mountpoint ZFS; snapshots ZFS ficarão indisponíveis." >&2
fi

PRODUCT_CREATED=false
if [ ! -d "$PRODUCT_DIR" ]; then
  PRODUCT_CREATED=true
fi
mkdir -p "$APP_DIR/postgres" "$PRODUCT_DIR" "$APP_DIR/secrets"
chmod 0750 "$APP_DIR/postgres" "$APP_DIR/secrets"
if [ "$PRODUCT_CREATED" = true ] || [ "$(stat -c %u "$PRODUCT_DIR")" = "0" ]; then
  chown 568:568 "$PRODUCT_DIR"
fi
if command -v setpriv >/dev/null 2>&1; then
  if ! setpriv --reuid=568 --regid=568 --clear-groups test -w "$PRODUCT_DIR"; then
    echo "AVISO: UID 568 não grava em $PRODUCT_DIR; ajuste a ACL do dataset." >&2
  fi
fi

GENERATED_KEYS=""
ensure_secret POSTGRES_PASSWORD "$APP_DIR/secrets/postgres_password" 32
ensure_secret OMNIKESTRAPIM_API_KEY "" 32
ensure_secret OMNIKESTRAPIM_SESSION_SECRET "" 32
ensure_secret OMNIKESTRAPIM_ADMIN_PASSWORD "" 24

prompt_meli() { # ARQUIVO VARIAVEL_DE_AMBIENTE PROMPT OCULTO
  local file="$1" env_name="$2" prompt="$3" hidden="$4" value=""
  value="${!env_name:-}"
  if [ -s "$file" ]; then
    return 0
  fi
  if [ -z "$value" ] && [ "$YES" != true ] && [ -t 0 ]; then
    if [ "$hidden" = true ]; then
      read -r -s -p "$prompt: " value
      echo
    else
      read -r -p "$prompt: " value
    fi
  fi
  if [ -z "$value" ]; then
    echo "AVISO: $prompt não informado; arquivo vazio criado em $file. Preencha-o e reinicie o backend." >&2
  fi
  printf '%s' "$value" > "$file"
}

if [ "$ENABLE_MARKETPLACE" = "true" ]; then
  if [ ! -s "$APP_DIR/secrets/marketplace_token_key" ]; then
    openssl rand -base64 32 | tr '+/' '-_' > "$APP_DIR/secrets/marketplace_token_key"
  fi
  ensure_secret MARKETPLACE_ACTION_TOKEN "$APP_DIR/secrets/marketplace_action_token" 32
  prompt_meli "$APP_DIR/secrets/mercadolivre_client_id" MELI_CLIENT_ID "Mercado Livre client ID" false
  prompt_meli "$APP_DIR/secrets/mercadolivre_client_secret" MELI_CLIENT_SECRET "Mercado Livre client secret" true
  chmod 0440 "$APP_DIR/secrets"/mercadolivre_* "$APP_DIR/secrets"/marketplace_*
  chown 568:568 "$APP_DIR/secrets"/mercadolivre_* "$APP_DIR/secrets"/marketplace_*
fi

if [ "$ACTION" = "upgrade" ]; then
  if [ "$SKIP_SNAPSHOT" = false ] && [ -z "$ROOT_DS" ]; then
    echo "ZFS indisponível; use --skip-snapshot ou prepare datasets ZFS." >&2
    exit 1
  fi
  bash "$SCRIPT_DIR/backup-truenas.sh" || exit 1
  if [ "$SKIP_SNAPSHOT" = false ]; then
    stamp="$(date +%Y%m%d-%H%M%S)"
    for dataset_path in "$APP_DIR/postgres" "$PRODUCT_DIR"; do
      dataset="$(zfs list -H -o name "$dataset_path" 2>/dev/null)" || {
        echo "Não é um dataset ZFS: $dataset_path (use --skip-snapshot)." >&2
        exit 1
      }
      zfs snapshot "${dataset}@pre-upgrade-$stamp" || exit 1
    done
  fi
fi

compose config --quiet
compose pull
compose up -d

HEALTH_HOST="$([ "$BIND_IP" = "0.0.0.0" ] && echo "127.0.0.1" || echo "$BIND_IP")"
for _ in $(seq 1 60); do
  health="$(curl -fsS "http://$HEALTH_HOST:$PORT/api/health" 2>/dev/null)" || true
  if [ -n "$health" ]; then
    READY="$(curl -s -o /dev/null -w '%{http_code}' "http://$HEALTH_HOST:$PORT/api/ready" || true)"
    if [ "$READY" != "200" ]; then
      echo "AVISO: pasta de produtos não pronta (/api/ready=$READY). Verifique UID 568 em $PRODUCT_DIR." >&2
      exit 3
    fi
    echo "OmnIkestrAPIM iniciado em http://$HEALTH_HOST:$PORT"
    if [[ " $GENERATED_KEYS " == *" OMNIKESTRAPIM_ADMIN_PASSWORD "* ]]; then
      echo "Senha inicial do administrador: $(get_env OMNIKESTRAPIM_ADMIN_PASSWORD)"
    else
      echo "Senha mantida; consulte docker/.env."
    fi
    echo "$health"
    exit 0
  fi
  sleep 2
done

compose logs --tail 100 backend 2>/dev/null || true
echo "O backend não respondeu em 120 segundos." >&2
exit 1
