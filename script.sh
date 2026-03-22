#!/usr/bin/env bash
set -Eeuo pipefail

###############################################################################
# install_cloud_tools_debian.sh
#
# Instala, configura y valida (smoke test) las siguientes herramientas en una
# máquina Debian sin requisitos previos:
#   - cloud_enum
#   - CloudBrute
#   - Prowler
#   - ScoutSuite
#   - Pacu
#   - Stormspotter
#   - PMapper
#   - Cloudsplaining
#
# Objetivo:
#   - Preparar una estación Debian "limpia" para evaluación de seguridad cloud.
#   - Evitar conflictos entre dependencias usando entornos virtuales por herramienta.
#   - Usar Docker cuando el método es más estable o evita incompatibilidades de Python.
#
# Consideraciones importantes:
#   - Este script NO ejecuta auditorías reales contra cuentas cloud.
#   - Solo instala, deja la configuración base y hace validaciones con --help,
#     -v o arranque de servicios locales.
#   - Las herramientas que requieren credenciales cloud deberán usarse después
#     de configurar ~/.aws, ~/.azure, ~/.config/gcloud, variables de entorno, etc.
#   - Stormspotter se deja corriendo en local por Docker Compose.
#   - Prowler se expone mediante un wrapper que ejecuta el contenedor oficial.
#
# Uso:
#   chmod +x install_cloud_tools_debian.sh
#   sudo ./install_cloud_tools_debian.sh
#
# Uso autorizado únicamente.
###############################################################################

SCRIPT_NAME="$(basename "$0")"
TARGET_USER="${SUDO_USER:-$USER}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
WORKDIR="${TARGET_HOME}/cloud-security-tools"
SRC_DIR="${WORKDIR}/src"
VENV_DIR="${WORKDIR}/venvs"
BIN_DIR="${WORKDIR}/bin"
STATE_DIR="${WORKDIR}/state"
LOG_DIR="${WORKDIR}/logs"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
LOG_FILE="${LOG_DIR}/install_${TIMESTAMP}.log"

mkdir -p "$SRC_DIR" "$VENV_DIR" "$BIN_DIR" "$STATE_DIR" "$LOG_DIR"

###############################################################################
# Logging y manejo de errores
###############################################################################
log()  { echo -e "[+] $*" | tee -a "$LOG_FILE"; }
warn() { echo -e "[!] $*" | tee -a "$LOG_FILE"; }
die()  { echo -e "[x] $*" | tee -a "$LOG_FILE"; exit 1; }

on_error() {
  local exit_code=$?
  warn "Error en línea ${BASH_LINENO[0]} (comando: ${BASH_COMMAND})"
  warn "Revisa el log: ${LOG_FILE}"
  exit "$exit_code"
}
trap on_error ERR

###############################################################################
# Validaciones base
###############################################################################
require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    die "Ejecuta este script como root o con sudo."
  fi
}

run_as_target_user() {
  if [[ "$EUID" -eq 0 && "$TARGET_USER" != "root" ]]; then
    sudo -H -u "$TARGET_USER" bash -lc "$*"
  else
    bash -lc "$*"
  fi
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

choose_python() {
  # Preferimos versiones oficialmente soportadas por varias de estas herramientas.
  for py in python3.11 python3.10 python3.9 python3; do
    if command_exists "$py"; then
      echo "$py"
      return 0
    fi
  done
  return 1
}

GIT_SAFE_DIR() {
  git config --global --add safe.directory "$1" >/dev/null 2>&1 || true
}

###############################################################################
# Instalación de dependencias del sistema
###############################################################################
install_system_packages() {
  log "Actualizando repositorios APT..."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y

  log "Instalando dependencias base del sistema..."
  # Nota: 'software-properties-common' no está disponible en Debian Trixie
  # estable en todos los mirrors, y este script no lo necesita realmente.
  apt-get install -y \
    ca-certificates \
    curl \
    wget \
    git \
    unzip \
    jq \
    gnupg \
    lsb-release \
    build-essential \
    pkg-config \
    libssl-dev \
    libffi-dev \
    python3 \
    python3-pip \
    python3-venv \
    python3-dev \
    python3-setuptools \
    python3-wheel \
    pipx \
    graphviz \
    golang-go \
    docker.io \
    openssh-client \
    xz-utils \
    rsync \
    openssl \
    net-tools \
    nmap \
    tcpdump

  # Intento opcional por una versión de Python con mejor compatibilidad.
  apt-get install -y python3.11 python3.11-venv python3.11-dev >/dev/null 2>&1 || true
  apt-get install -y docker-compose-plugin >/dev/null 2>&1 || true
  apt-get install -y docker-compose >/dev/null 2>&1 || true

  log "Habilitando y arrancando Docker..."
  systemctl enable --now docker

  if getent group docker >/dev/null 2>&1 && [[ -n "${SUDO_USER:-}" ]]; then
    usermod -aG docker "$TARGET_USER" || true
  fi
}

###############################################################################
# Utilidades Git / Python / Docker
###############################################################################
clone_or_update_repo() {
  local repo_url="$1"
  local dest_dir="$2"

  if [[ -d "$dest_dir/.git" ]]; then
    log "Actualizando repo existente: $dest_dir"
    GIT_SAFE_DIR "$dest_dir"
    git -C "$dest_dir" fetch --all --tags --prune
    git -C "$dest_dir" pull --ff-only || warn "No se pudo hacer fast-forward pull en $dest_dir; se continúa con el estado actual."
  else
    log "Clonando: $repo_url"
    git clone "$repo_url" "$dest_dir"
  fi
}

create_venv() {
  local name="$1"
  local python_bin="$2"
  local venv_path="${VENV_DIR}/${name}"

  if [[ ! -d "$venv_path" ]]; then
    log "Creando virtualenv: $venv_path"
    "$python_bin" -m venv "$venv_path"
  fi

  "$venv_path/bin/pip" install --upgrade pip setuptools wheel
}

create_wrapper() {
  local wrapper_path="$1"
  local wrapper_content="$2"

  cat > "$wrapper_path" <<WRAPPER
#!/usr/bin/env bash
set -Eeuo pipefail
$wrapper_content
WRAPPER
  chmod +x "$wrapper_path"
}

detect_compose_cmd() {
  if docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD=(docker compose)
  elif command_exists docker-compose; then
    COMPOSE_CMD=(docker-compose)
  else
    die "No se encontró Docker Compose (ni plugin 'docker compose' ni binario 'docker-compose')."
  fi
}

###############################################################################
# Instalación de herramientas
###############################################################################
install_cloud_enum() {
  local repo_dir="${SRC_DIR}/cloud_enum"
  local venv_path="${VENV_DIR}/cloud_enum"

  clone_or_update_repo "https://github.com/initstring/cloud_enum" "$repo_dir"
  create_venv "cloud_enum" "$PYTHON_BIN"

  log "Instalando dependencias de cloud_enum..."
  "$venv_path/bin/pip" install -r "$repo_dir/requirements.txt"

  create_wrapper "/usr/local/bin/cloud_enum" \
"exec '${venv_path}/bin/python' '${repo_dir}/cloud_enum.py' \"\$@\""

  cloud_enum -h >/dev/null 2>&1
  log "cloud_enum instalado y validado."
}

install_cloudbrute() {
  local repo_dir="${SRC_DIR}/CloudBrute"
  local bin_out="${BIN_DIR}/CloudBrute"

  clone_or_update_repo "https://github.com/0xsha/CloudBrute" "$repo_dir"

  log "Compilando CloudBrute desde código fuente..."
  (cd "$repo_dir" && go build -o "$bin_out" main.go)

  create_wrapper "/usr/local/bin/CloudBrute" \
"cd '${repo_dir}' && exec '${bin_out}' \"\$@\""

  # Alias en minúsculas para comodidad.
  ln -sf /usr/local/bin/CloudBrute /usr/local/bin/cloudbrute

  # Ajuste opcional: crear un ejemplo local de config para el usuario.
  mkdir -p "${WORKDIR}/config/cloudbrute"
  if [[ -f "${repo_dir}/config/config.yaml" && ! -f "${WORKDIR}/config/cloudbrute/config.yaml" ]]; then
    cp "${repo_dir}/config/config.yaml" "${WORKDIR}/config/cloudbrute/config.yaml"
  fi

  CloudBrute --help >/dev/null 2>&1
  log "CloudBrute instalado y validado."
}

install_scoutsuite() {
  local repo_dir="${SRC_DIR}/ScoutSuite"
  local venv_path="${VENV_DIR}/scoutsuite"

  clone_or_update_repo "https://github.com/nccgroup/ScoutSuite" "$repo_dir"
  create_venv "scoutsuite" "$PYTHON_BIN"

  log "Instalando ScoutSuite..."
  "$venv_path/bin/pip" install -r "$repo_dir/requirements.txt"

  create_wrapper "/usr/local/bin/scout" \
"exec '${venv_path}/bin/python' '${repo_dir}/scout.py' \"\$@\""

  ln -sf /usr/local/bin/scout /usr/local/bin/scoutsuite

  scout --help >/dev/null 2>&1
  log "ScoutSuite instalado y validado."
}

install_pacu() {
  local repo_dir="${SRC_DIR}/pacu"
  local venv_path="${VENV_DIR}/pacu"

  clone_or_update_repo "https://github.com/RhinoSecurityLabs/pacu" "$repo_dir"
  create_venv "pacu" "$PYTHON_BIN"

  log "Instalando Pacu..."
  "$venv_path/bin/pip" install "$repo_dir"

  create_wrapper "/usr/local/bin/pacu" \
"exec '${venv_path}/bin/pacu' \"\$@\""

  pacu --help >/dev/null 2>&1 || warn "Pacu quedó instalado, pero '--help' no respondió como se esperaba."
  log "Pacu instalado."
}

install_pmapper() {
  local repo_dir="${SRC_DIR}/PMapper"
  local venv_path="${VENV_DIR}/pmapper"
  local site_pkg_case_dict=""

  clone_or_update_repo "https://github.com/nccgroup/PMapper" "$repo_dir"
  create_venv "pmapper" "$PYTHON_BIN"

  log "Instalando PMapper en virtualenv local..."
  "$venv_path/bin/pip" install "$repo_dir"

  # Parche de compatibilidad para Python >= 3.10:
  # principalmapper 1.1.5 importa Mapping/MutableMapping desde collections,
  # lo que rompe en Python modernos.
  site_pkg_case_dict="$(find "$venv_path/lib" -type f -path '*/site-packages/principalmapper/util/case_insensitive_dict.py' | head -n 1 || true)"

  if [[ -n "$site_pkg_case_dict" && -f "$site_pkg_case_dict" ]]; then
    if grep -q 'from collections import Mapping, MutableMapping, OrderedDict' "$site_pkg_case_dict"; then
      log "Aplicando parche de compatibilidad a PMapper para Python moderno..."
      python3 - "$site_pkg_case_dict" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
s = s.replace(
    "from collections import Mapping, MutableMapping, OrderedDict",
    "from collections import OrderedDict\nfrom collections.abc import Mapping, MutableMapping",
)
p.write_text(s)
print(f"Patched: {p}")
PY
    fi
  fi

  create_wrapper "/usr/local/bin/pmapper" '''
VENV_BIN="'"${venv_path}"'/bin"
if [[ -x "${VENV_BIN}/pmapper" ]]; then
  exec "${VENV_BIN}/pmapper" "$@"
else
  exec "'"${venv_path}"'/bin/python" -m principalmapper "$@"
fi
'''

  if [[ -x "${venv_path}/bin/pmapper" ]]; then
    "${venv_path}/bin/pmapper" -h >/dev/null 2>&1
  else
    "${venv_path}/bin/python" -m principalmapper -h >/dev/null 2>&1
  fi
  log "PMapper instalado y validado."
}

install_cloudsplaining() {
  local repo_dir="${SRC_DIR}/cloudsplaining"
  local venv_path="${VENV_DIR}/cloudsplaining"

  clone_or_update_repo "https://github.com/salesforce/cloudsplaining" "$repo_dir"
  create_venv "cloudsplaining" "$PYTHON_BIN"

  log "Instalando Cloudsplaining..."
  "$venv_path/bin/pip" install "$repo_dir"

  create_wrapper "/usr/local/bin/cloudsplaining" \
"exec '${venv_path}/bin/cloudsplaining' \"\$@\""

  cloudsplaining --help >/dev/null 2>&1
  log "Cloudsplaining instalado y validado."
}

install_prowler() {
  local repo_dir="${SRC_DIR}/prowler"

  clone_or_update_repo "https://github.com/prowler-cloud/prowler" "$repo_dir"

  log "Descargando imagen Docker oficial documentada para Prowler CLI..."
  docker pull toniblyx/prowler:latest

  # Wrapper para usar Prowler desde cualquier directorio.
  create_wrapper "/usr/local/bin/prowler" '
OUTDIR="${PWD}/prowler-output"
mkdir -p "$OUTDIR"

DOCKER_ARGS=(--rm -ti --name prowler)
MOUNTS=(-v "$OUTDIR:/home/prowler/output")

# Montajes comunes para credenciales si existen.
[[ -d "$HOME/.aws" ]] && MOUNTS+=( -v "$HOME/.aws:/root/.aws:ro" )
[[ -d "$HOME/.azure" ]] && MOUNTS+=( -v "$HOME/.azure:/root/.azure:ro" )
[[ -d "$HOME/.config/gcloud" ]] && MOUNTS+=( -v "$HOME/.config/gcloud:/root/.config/gcloud:ro" )

# Reexpone variables de entorno comunes si existen.
for env_name in \
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_DEFAULT_REGION AWS_PROFILE \
  AWS_SHARED_CREDENTIALS_FILE AWS_CONFIG_FILE \
  AZURE_CLIENT_ID AZURE_TENANT_ID AZURE_CLIENT_SECRET AZURE_SUBSCRIPTION_ID \
  GOOGLE_APPLICATION_CREDENTIALS; do
  if [[ -n "${!env_name:-}" ]]; then
    DOCKER_ARGS+=( --env "$env_name" )
  fi
done

exec docker run "${DOCKER_ARGS[@]}" "${MOUNTS[@]}" toniblyx/prowler:latest "$@"'

  docker run --rm toniblyx/prowler:latest -v >/dev/null 2>&1 || true
  log "Prowler instalado. Usa 'prowler aws ...', 'prowler azure ...' o 'prowler gcp ...' según tu caso."
}

install_stormspotter() {
  local repo_dir="${SRC_DIR}/Stormspotter"
  local override_file="${repo_dir}/docker-compose.override.yml"
  local password_file="${STATE_DIR}/stormspotter_neo4j_password.txt"
  local neo4j_password

  clone_or_update_repo "https://github.com/Azure/Stormspotter" "$repo_dir"
  detect_compose_cmd

  if [[ ! -f "$password_file" ]]; then
    neo4j_password="$(python3 - <<'PY'
import secrets
import string
alphabet = string.ascii_letters + string.digits
print(''.join(secrets.choice(alphabet) for _ in range(24)))
PY
)"
    echo "$neo4j_password" > "$password_file"
    chmod 600 "$password_file"
  else
    neo4j_password="$(cat "$password_file")"
  fi

  # Override para no dejar la contraseña por defecto del repo.
  cat > "$override_file" <<YAML
services:
  stormspotter-neo4j:
    environment:
      NEO4J_AUTH: "neo4j/${neo4j_password}"
YAML

  create_wrapper "/usr/local/bin/stormspotter-up" \
"cd '${repo_dir}'
if docker compose version >/dev/null 2>&1; then
  exec docker compose up -d
elif command -v docker-compose >/dev/null 2>&1; then
  exec docker-compose up -d
else
  echo 'Docker Compose no está disponible.' >&2
  exit 1
fi"

  create_wrapper "/usr/local/bin/stormspotter-down" \
"cd '${repo_dir}'
if docker compose version >/dev/null 2>&1; then
  exec docker compose down
elif command -v docker-compose >/dev/null 2>&1; then
  exec docker-compose down
else
  echo 'Docker Compose no está disponible.' >&2
  exit 1
fi"

  create_wrapper "/usr/local/bin/stormspotter-logs" \
"cd '${repo_dir}'
if docker compose version >/dev/null 2>&1; then
  exec docker compose logs -f
elif command -v docker-compose >/dev/null 2>&1; then
  exec docker-compose logs -f
else
  echo 'Docker Compose no está disponible.' >&2
  exit 1
fi"

  log "Levantando Stormspotter con Docker Compose..."
  (cd "$repo_dir" && "${COMPOSE_CMD[@]}" up -d)

  log "Stormspotter instalado y arrancado."
}

###############################################################################
# Resumen
###############################################################################
print_summary() {
  local stormspotter_pass="(no disponible)"
  [[ -f "${STATE_DIR}/stormspotter_neo4j_password.txt" ]] && stormspotter_pass="$(cat "${STATE_DIR}/stormspotter_neo4j_password.txt")"

  cat <<SUMMARY | tee -a "$LOG_FILE"

===============================================================================
INSTALACIÓN COMPLETADA
===============================================================================
Usuario objetivo         : ${TARGET_USER}
Home del usuario         : ${TARGET_HOME}
Workspace                : ${WORKDIR}
Python usado en venvs    : ${PYTHON_BIN}
Log                      : ${LOG_FILE}

Herramientas disponibles:
  - cloud_enum
  - CloudBrute / cloudbrute
  - scout / scoutsuite
  - pacu
  - pmapper
  - cloudsplaining
  - prowler
  - stormspotter-up / stormspotter-down / stormspotter-logs

Notas rápidas de uso:
  1) cloud_enum:
     cloud_enum -k empresa -qs

  2) CloudBrute:
     Edita si deseas: ${WORKDIR}/config/cloudbrute/config.yaml
     CloudBrute --help

  3) ScoutSuite:
     scout aws --help
     scout azure --help
     scout gcp --help

  4) Pacu:
     pacu

  5) PMapper:
     pmapper --help

  6) Cloudsplaining:
     cloudsplaining --help

  7) Prowler:
     prowler -v
     prowler aws
     prowler azure --az-cli-auth
     prowler gcp

  8) Stormspotter:
     UI frontend : http://127.0.0.1:9091
     Neo4j HTTP  : http://127.0.0.1:7474
     Neo4j user  : neo4j
     Neo4j pass  : ${stormspotter_pass}

Recomendaciones posteriores:
  - Cierra sesión y vuelve a entrar si quieres usar Docker sin sudo.
  - Configura credenciales cloud antes de lanzar auditorías reales.
  - Revisa siempre el README/Wiki de cada proyecto antes de un uso operativo.
===============================================================================
SUMMARY
}

###############################################################################
# Main
###############################################################################
main() {
  require_root
  install_system_packages

  PYTHON_BIN="$(choose_python)" || die "No se encontró una versión utilizable de Python 3."
  log "Python seleccionado para virtualenvs: ${PYTHON_BIN}"

  install_cloud_enum
  install_cloudbrute
  install_prowler
  install_scoutsuite
  install_pacu
  install_stormspotter
  install_pmapper
  install_cloudsplaining

  chown -R "$TARGET_USER":"$TARGET_USER" "$WORKDIR" || true
  print_summary
}

main "$@"
