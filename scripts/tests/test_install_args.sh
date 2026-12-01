#!/usr/bin/env bash
set -uo pipefail

PROJECT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
INSTALL="$PROJECT_DIR/scripts/install-truenas.sh"
fail() { echo "FALHA: $*" >&2; exit 1; }

output="$(bash "$INSTALL" --help 2>&1)"; code=$?
[ "$code" -eq 0 ] || fail "--help deveria sair com 0 (saiu com $code)"
[[ "$output" == *"--apps-root"* ]] || fail "--help não documenta --apps-root"

bash "$INSTALL" --opcao-inexistente >/dev/null 2>&1; code=$?
[ "$code" -eq 2 ] || fail "opção desconhecida deveria sair com 2 (saiu com $code)"

bash "$INSTALL" --proxy-ip >/dev/null 2>&1; code=$?
[ "$code" -eq 2 ] || fail "--proxy-ip sem valor deveria sair com 2 (saiu com $code)"

bash "$INSTALL" --apps-root >/dev/null 2>&1; code=$?
[ "$code" -eq 2 ] || fail "--apps-root sem valor deveria sair com 2 (saiu com $code)"

echo "install args tests passed"
