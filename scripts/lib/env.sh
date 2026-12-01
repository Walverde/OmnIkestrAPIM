#!/usr/bin/env bash
# shellcheck disable=SC2154  # ENV_FILE e PROJECT_DIR são definidos por quem faz source
# Funções compartilhadas pelos scripts do TrueNAS.
# Requer: ENV_FILE (caminho do .env) e, para compose(), PROJECT_DIR.
# Este arquivo é lido com "source"; não executa nada sozinho.

get_env() {
  [ -f "$ENV_FILE" ] || return 0
  awk -F= -v key="$1" '$1 == key { sub(/^[^=]*=/, ""); print; exit }' "$ENV_FILE"
}

set_env() {
  local key="$1" value="$2" tmp
  tmp="$(mktemp)"
  { grep -v "^${key}=" "$ENV_FILE" || true; } > "$tmp"
  printf '%s=%s\n' "$key" "$value" >> "$tmp"
  cat "$tmp" > "$ENV_FILE"   # preserva dono e modo do .env
  rm -f "$tmp"
}

# ensure_secret CHAVE ARQUIVO BYTES
# - se ARQUIVO existir e não estiver vazio, ele é a fonte da verdade;
# - senão usa o valor já salvo no .env;
# - senão gera um novo e registra a chave em GENERATED_KEYS.
ensure_secret() {
  local key="$1" file="$2" bytes="$3" value
  value="$(get_env "$key")"
  if [ -n "$file" ] && [ -s "$file" ]; then
    value="$(cat "$file")"
  fi
  if [ -z "$value" ]; then
    value="$(openssl rand -hex "$bytes")"
    GENERATED_KEYS="${GENERATED_KEYS:-} $key"
  fi
  if [ "$(get_env "$key")" != "$value" ]; then
    set_env "$key" "$value"
  fi
  if [ -n "$file" ]; then
    if [ ! -s "$file" ]; then
      printf '%s' "$value" > "$file"
    fi
    chmod 0440 "$file"
    if [ "$(id -u)" -eq 0 ]; then
      chown 568:568 "$file"
    fi
  fi
}

# compose [argumentos...] — usa sempre o mesmo conjunto de arquivos.
# COMPOSE_MAIN_FILE (ambiente ou .env) troca o arquivo principal.
compose() {
  local main_file="${COMPOSE_MAIN_FILE:-$(get_env COMPOSE_MAIN_FILE)}"
  main_file="${main_file:-docker/docker-compose.truenas.yml}"
  case "$main_file" in
    /*) ;;
    *) main_file="${PROJECT_DIR:?PROJECT_DIR não definido}/$main_file" ;;
  esac
  local args=(-f "$main_file")
  if [ -f "$ENV_FILE" ]; then
    args=(--env-file "$ENV_FILE" "${args[@]}")
  fi
  if [ "$(get_env ENABLE_MARKETPLACE)" = "true" ]; then
    args+=(-f "${PROJECT_DIR:?PROJECT_DIR não definido}/docker/docker-compose.marketplace.yml")
  fi
  docker compose "${args[@]}" "$@"
}
