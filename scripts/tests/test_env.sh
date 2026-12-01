#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
# shellcheck source=scripts/lib/env.sh
source "$PROJECT_DIR/scripts/lib/env.sh"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
ENV_FILE="$TMP_DIR/test.env"
touch "$ENV_FILE"
chmod 600 "$ENV_FILE"

fail() { echo "FALHA: $*" >&2; exit 1; }

# 1) ensure_secret é idempotente e registra a geração só na primeira vez
GENERATED_KEYS=""
ensure_secret TEST_API_KEY "" 32
FIRST="$(get_env TEST_API_KEY)"
[ -n "$FIRST" ] || fail "segredo não gerado"
[ "${#FIRST}" -eq 64 ] || fail "tamanho inesperado: ${#FIRST}"
[[ " $GENERATED_KEYS " == *" TEST_API_KEY "* ]] || fail "GENERATED_KEYS não registrou"
GENERATED_KEYS=""
ensure_secret TEST_API_KEY "" 32
[ "$FIRST" = "$(get_env TEST_API_KEY)" ] || fail "segredo mudou na 2ª execução"
[ -z "$GENERATED_KEYS" ] || fail "GENERATED_KEYS não deveria registrar na 2ª execução"

# 2) set_env preserva o resto e aceita caracteres especiais
set_env EXISTING "preserved"
set_env SPECIAL "a|b&c=d"
[ "$(get_env EXISTING)" = "preserved" ] || fail "EXISTING perdido"
[ "$(get_env SPECIAL)" = "a|b&c=d" ] || fail "valor especial corrompido"
set_env EXISTING "changed"
[ "$(grep -c '^EXISTING=' "$ENV_FILE")" -eq 1 ] || fail "chave duplicada"

# 3) o arquivo de secret prevalece sobre o .env
printf '%s' "file-wins" > "$TMP_DIR/secret"
set_env TEST_SECRET "env-wins"
ensure_secret TEST_SECRET "$TMP_DIR/secret" 32
[ "$(get_env TEST_SECRET)" = "file-wins" ] || fail "arquivo não prevaleceu"

# 4) arquivo ausente é criado a partir do .env
set_env FROM_ENV "from-env-value"
ensure_secret FROM_ENV "$TMP_DIR/from_env_file" 32
[ "$(cat "$TMP_DIR/from_env_file")" = "from-env-value" ] || fail "arquivo não criado a partir do .env"

# 5) compose(): monta sempre o mesmo conjunto de arquivos
docker() { printf '%s\n' "$@" > "$TMP_DIR/docker.args"; }
PROJECT_DIR="/proj"
compose up -d
EXPECTED="compose
--env-file
$ENV_FILE
-f
/proj/docker/docker-compose.truenas.yml
up
-d"
[ "$(cat "$TMP_DIR/docker.args")" = "$EXPECTED" ] || fail "compose padrão inesperado"

set_env ENABLE_MARKETPLACE true
compose config
grep -qx '/proj/docker/docker-compose.marketplace.yml' "$TMP_DIR/docker.args" || fail "override do marketplace ausente"
set_env ENABLE_MARKETPLACE false

COMPOSE_MAIN_FILE="/abs/zero.yml" compose ps
grep -qx '/abs/zero.yml' "$TMP_DIR/docker.args" || fail "COMPOSE_MAIN_FILE absoluto ignorado"
COMPOSE_MAIN_FILE="docker/docker-compose.truenas.zero.yml" compose ps
grep -qx '/proj/docker/docker-compose.truenas.zero.yml' "$TMP_DIR/docker.args" || fail "COMPOSE_MAIN_FILE relativo ignorado"

SAVED_ENV_FILE="$ENV_FILE"
ENV_FILE="$TMP_DIR/inexistente.env"
compose ps
if grep -qx -- '--env-file' "$TMP_DIR/docker.args"; then fail "--env-file não deveria aparecer sem .env"; fi
ENV_FILE="$SAVED_ENV_FILE"

echo "env.sh tests passed"
