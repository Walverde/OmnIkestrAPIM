#!/usr/bin/env python3
"""Valida o YAML zero-config sem precisar de Docker.

- estrutura do compose (serviços, dependências, volumes, defaults);
- o script do serviço `init` é executado de verdade em diretórios temporários;
- os tamanhos mínimos dos segredos são conferidos contra o código do backend.
"""
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
COMPOSE = ROOT / "docker" / "docker-compose.truenas.zero.yml"
AUTH = ROOT / "services" / "backend" / "backend_core" / "api" / "auth.py"


def fail(message):
    print(f"FALHA: {message}", file=sys.stderr)
    sys.exit(1)


def check(condition, message):
    if not condition:
        fail(message)


raw = COMPOSE.read_text(encoding="utf-8")
data = yaml.safe_load(raw)
services = data["services"]

# --- estrutura -------------------------------------------------------------
check(set(services) == {"init", "db", "backend", "watcher"}, f"serviços inesperados: {sorted(services)}")
check("secrets" not in data, "o YAML zero-config não pode exigir arquivos de secret no host")
check(set(data["volumes"]) == {"omnikestr_config", "omnikestr_db"}, "volumes nomeados inesperados")

# nenhuma variável obrigatória; toda ${VAR} precisa de valor padrão
check(":?" not in raw, "variável obrigatória (:?) encontrada")
for match in re.finditer(r"(?<!\$)\$\{([^}]*)\}", raw):   # "$${...}" é shell, não compose
    check(":-" in match.group(1), f"variável sem valor padrão: ${{{match.group(1)}}}")

# um único ponto de edição: todos os binds de produtos usam o mesmo caminho
products = data["x-products-path"]
check(products.startswith("/mnt/"), "x-products-path deve apontar para /mnt/...")
for name in ("init", "backend", "watcher"):
    binds = [v for v in services[name]["volumes"] if isinstance(v, dict) and v.get("type") == "bind"]
    check(len(binds) == 1, f"{name}: esperado 1 bind de produtos")
    check(binds[0]["source"] == products, f"{name}: bind de produtos diverge do x-products-path")
    check(binds[0]["bind"]["create_host_path"] is False, f"{name}: create_host_path deve ser false")
check(
    [v for v in services["watcher"]["volumes"] if isinstance(v, dict) and v.get("type") == "bind"][0]["read_only"] is True,
    "watcher deve montar produtos somente leitura",
)
check(raw.count("SEU_POOL") == 1, "o marcador SEU_POOL deve aparecer uma única vez")

# --- ordem de subida -------------------------------------------------------
check(services["init"]["restart"] == "no", "init deve ter restart: no")
check(services["db"]["depends_on"]["init"]["condition"] == "service_completed_successfully", "db deve esperar o init")
check(services["backend"]["depends_on"]["db"]["condition"] == "service_healthy", "backend deve esperar o db saudável")
check(services["watcher"]["depends_on"]["backend"]["condition"] == "service_healthy", "watcher deve esperar o backend saudável")

# --- segredos por arquivo, sempre somente leitura --------------------------
for name in ("db", "backend", "watcher"):
    check("omnikestr_config:/config:ro" in services[name]["volumes"], f"{name}: /config deve ser :ro")
backend_env = services["backend"]["environment"]
for variable, filename in (
    ("OMNIKESTRAPIM_API_KEY_FILE", "api_key"),
    ("OMNIKESTRAPIM_ADMIN_PASSWORD_FILE", "admin_password"),
    ("OMNIKESTRAPIM_SESSION_SECRET_FILE", "session_secret"),
):
    check(backend_env.get(variable) == f"/config/{filename}", f"backend: {variable} incorreta")
for variable in ("OMNIKESTRAPIM_API_KEY", "OMNIKESTRAPIM_ADMIN_PASSWORD", "OMNIKESTRAPIM_SESSION_SECRET"):
    check(variable not in backend_env, f"backend: {variable} em texto puro não deve existir")
check(services["watcher"]["environment"]["OMNIKESTRAPIM_API_KEY_FILE"] == "/config/api_key", "watcher: chave por arquivo incorreta")
check(services["db"]["environment"]["POSTGRES_PASSWORD_FILE"] == "/config/postgres_password", "db: senha por arquivo incorreta")

# --- hardening preservado ---------------------------------------------------
for name in ("backend", "watcher"):
    check("ALL" in services[name]["cap_drop"], f"{name}: cap_drop ALL ausente")
    check(any("tmpfs" in str(t) or t.startswith("/tmp") for t in services[name]["tmpfs"]), f"{name}: tmpfs ausente")
for name in ("db", "backend", "watcher"):
    check("no-new-privileges:true" in services[name]["security_opt"], f"{name}: no-new-privileges ausente")
    check("healthcheck" in services[name], f"{name}: healthcheck ausente")

# --- limites mínimos do backend vs. valores gerados ------------------------
auth_source = AUTH.read_text(encoding="utf-8")
min_admin = int(re.search(r"len\(admin_password\) < (\d+)", auth_source).group(1))
min_api = int(re.search(r"len\(api_key\) < (\d+)", auth_source).group(1))
min_session = int(re.search(r"len\(session_secret\) < (\d+)", auth_source).group(1))

# --- execução real do script do init ---------------------------------------
script = services["init"]["command"][0]
check("$" not in script, "o script do init não pode conter '$' (interpolação do compose)")


def run_init(config_dir, products_dir):
    env = dict(os.environ, CONFIG_DIR=str(config_dir), PRODUCTS_DIR=str(products_dir))
    result = subprocess.run(
        [sys.executable, "-c", script], env=env, capture_output=True, text=True, check=False
    )
    check(result.returncode == 0, f"init falhou: {result.stderr}")
    return result.stdout


with tempfile.TemporaryDirectory() as tmp:
    config = Path(tmp) / "config"
    products_dir = Path(tmp) / "products"
    products_dir.mkdir()

    first_output = run_init(config, products_dir)
    values = {name: (config / name).read_text(encoding="utf-8") for name in
              ("postgres_password", "api_key", "session_secret", "admin_password")}
    check(len(values["api_key"]) >= min_api, "api_key menor que o mínimo do backend")
    check(len(values["session_secret"]) >= min_session, "session_secret menor que o mínimo do backend")
    check(len(values["admin_password"]) >= min_admin, "admin_password menor que o mínimo do backend")
    check(len(set(values.values())) == 4, "segredos repetidos")
    check(all(re.fullmatch(r"[0-9a-f]+", v) for v in values.values()), "segredos devem ser hexadecimais")
    check(f"SENHA INICIAL DO ADMINISTRADOR: {values['admin_password']}" in first_output, "senha inicial não impressa")
    check("init concluido" in first_output, "init não sinalizou conclusão")
    check(oct((config / "postgres_password").stat().st_mode & 0o777) == "0o444", "modo do postgres_password")
    check(oct((config / "api_key").stat().st_mode & 0o777) == "0o440", "modo do api_key")

    second_output = run_init(config, products_dir)
    for name, value in values.items():
        check((config / name).read_text(encoding="utf-8") == value, f"{name} mudou na 2ª execução")
    check("SENHA INICIAL" not in second_output, "senha não deve ser reimpressa na 2ª execução")

    # arquivo vazio (execução interrompida) é regenerado
    (config / "api_key").chmod(0o600)
    (config / "api_key").write_text("", encoding="utf-8")
    run_init(config, products_dir)
    check(len((config / "api_key").read_text(encoding="utf-8")) >= min_api, "arquivo vazio não foi regenerado")

    if os.geteuid() == 0:
        check((config / "api_key").stat().st_uid == 568, "api_key deveria pertencer ao UID 568")
        check(products_dir.stat().st_uid == 568, "pasta de produtos de root deveria ir para o UID 568")
        other = Path(tmp) / "owned"
        other.mkdir()
        os.chown(other, 1234, 1234)
        run_init(Path(tmp) / "config2", other)
        check(other.stat().st_uid == 1234, "pasta já pertencente a outro usuário não pode ser alterada")

print("zero compose tests passed")
