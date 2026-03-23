#!/usr/bin/env bash

# ==============================================================================
# SCRIPT DE INSTALACIÓN: LABORATORIO PENTESTING CLOUD (Azure & GCP)
# Compatibilidad: Debian 13 (Trixie) / Ubuntu 22.04+
# PowerShell: instalación obligatoria desde GitHub Releases
# ==============================================================================

set -Eeuo pipefail
IFS=$'\n\t'

trap 'echo "[!] Error en la línea $LINENO. Revisa la salida anterior." >&2' ERR

TOOLS_DIR="${HOME}/cloud-tools"
MICROBURST_DIR="${TOOLS_DIR}/MicroBurst"
GCP_DIR="${TOOLS_DIR}/gcp_scanner"

log()  { echo -e "[+] $*"; }
info() { echo -e "[i] $*"; }
warn() { echo -e "[!] $*"; }

if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
  SUDO=""
else
  SUDO="sudo"
fi

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "[!] Comando requerido no encontrado: $1" >&2
    exit 1
  }
}

validate_os() {
  [[ -r /etc/os-release ]] || { echo "[!] No se pudo identificar el sistema operativo." >&2; exit 1; }

  # shellcheck disable=SC1091
  source /etc/os-release

  case "$ID" in
    debian)
      if [[ "${VERSION_ID}" != "13" ]]; then
        warn "Debian detectado (${VERSION_ID}). El objetivo validado es Debian 13. Se intentará continuar."
      fi
      ;;
    ubuntu)
      if ! dpkg --compare-versions "${VERSION_ID}" ge "22.04"; then
        echo "[!] Ubuntu ${VERSION_ID} no soportado. Se requiere Ubuntu 22.04 o superior." >&2
        exit 1
      fi
      ;;
    *)
      echo "[!] Distribución no soportada: ${ID:-desconocida}. Usa Debian 13 o Ubuntu 22.04+." >&2
      exit 1
      ;;
  esac
}

install_base_packages() {
  log "Instalando dependencias base"
  $SUDO apt-get update
  $SUDO apt-get install -y \
    ca-certificates \
    curl \
    git \
    python3 \
    python3-pip \
    python3-venv \
    wget \
    tar
}

install_powershell_from_github() {
  if command -v pwsh >/dev/null 2>&1; then
    info "PowerShell ya está instalado: $(pwsh -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')"
    return
  fi

  log "Instalando PowerShell desde GitHub Releases"

  local dpkg_arch github_arch pwsh_version pwsh_tar pwsh_url tmp_tar install_dir sha256_expected

  dpkg_arch="$(dpkg --print-architecture)"
  case "$dpkg_arch" in
    amd64) github_arch="x64" ;;
    arm64) github_arch="arm64" ;;
    armhf) github_arch="arm32" ;;
    *)
      echo "[!] Arquitectura no soportada para esta rutina: $dpkg_arch" >&2
      exit 1
      ;;
  esac

  # Puedes sobrescribir estas variables antes de ejecutar el script:
  # export PWSH_VERSION="7.6.0"
  # export PWSH_SHA256="04517472CF57D7F9CBD93897DA9BED467C73CA6063C29D7655EBC20AA1D6023F"
  pwsh_version="${PWSH_VERSION:-7.6.0}"
  pwsh_tar="powershell-${pwsh_version}-linux-${github_arch}.tar.gz"
  pwsh_url="https://github.com/PowerShell/PowerShell/releases/download/v${pwsh_version}/${pwsh_tar}"
  tmp_tar="/tmp/${pwsh_tar}"
  install_dir="/opt/microsoft/powershell/7"

  # Hash por defecto del release actual solo para x64/7.6.0
  sha256_expected="${PWSH_SHA256:-}"
  if [[ -z "$sha256_expected" && "$pwsh_version" == "7.6.0" && "$github_arch" == "x64" ]]; then
    sha256_expected="04517472CF57D7F9CBD93897DA9BED467C73CA6063C29D7655EBC20AA1D6023F"
  fi

  log "Descargando: $pwsh_url"
  wget -q --show-progress "$pwsh_url" -O "$tmp_tar"

  if [[ -n "$sha256_expected" ]]; then
    log "Verificando SHA256 del paquete descargado"
    echo "${sha256_expected}  ${tmp_tar}" | sha256sum -c -
  else
    warn "No se definió SHA256 para ${pwsh_tar}; se omite la validación de integridad."
  fi

  log "Instalando PowerShell en ${install_dir}"
  $SUDO mkdir -p "$install_dir"
  $SUDO tar zxf "$tmp_tar" -C "$install_dir"
  $SUDO chmod +x "${install_dir}/pwsh"

  if [[ -L /usr/bin/pwsh || -e /usr/bin/pwsh ]]; then
    $SUDO rm -f /usr/bin/pwsh
  fi
  $SUDO ln -s "${install_dir}/pwsh" /usr/bin/pwsh

  rm -f "$tmp_tar"

  log "PowerShell instalado correctamente: $(pwsh -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')"
}

install_microburst() {
  log "Descargando/actualizando MicroBurst"
  mkdir -p "$TOOLS_DIR"

  if [[ -d "$MICROBURST_DIR/.git" ]]; then
    git -C "$MICROBURST_DIR" pull --ff-only
  else
    git clone https://github.com/NetSPI/MicroBurst.git "$MICROBURST_DIR"
  fi

  cat > "${TOOLS_DIR}/load_microburst.ps1" <<'PS1'
Set-StrictMode -Version Latest
$modulePath = Join-Path $HOME 'cloud-tools/MicroBurst/MicroBurst.psm1'
if (-not (Test-Path $modulePath)) {
    throw "No se encontró MicroBurst en: $modulePath"
}
Import-Module $modulePath -Force
Get-Command -Module MicroBurst | Sort-Object Name
PS1
}

install_gcp_scanner() {
  log "Descargando/actualizando gcp_scanner"
  mkdir -p "$TOOLS_DIR"

  if [[ -d "$GCP_DIR/.git" ]]; then
    git -C "$GCP_DIR" pull --ff-only
  else
    git clone https://github.com/google/gcp_scanner.git "$GCP_DIR"
  fi

  log "Preparando entorno virtual de gcp_scanner"
  python3 -m venv "$GCP_DIR/venv"

  # shellcheck disable=SC1091
  source "$GCP_DIR/venv/bin/activate"
  python -m pip install --upgrade pip setuptools wheel
  python -m pip install "$GCP_DIR"
  deactivate

  log "gcp_scanner instalado correctamente"
}

print_summary() {
  cat <<EOF

========================================================
   LABORATORIO CLOUD INSTALADO / ACTUALIZADO
========================================================
Ruta base: ${TOOLS_DIR}

[PowerShell]
- Instalado desde GitHub Releases
- Verificar versión:
  pwsh -v

[Azure / MicroBurst]
- Repositorio: ${MICROBURST_DIR}
- Cargador PowerShell:
  pwsh -File "${TOOLS_DIR}/load_microburst.ps1"

[GCP / gcp_scanner]
- Activar entorno:
  source "${GCP_DIR}/venv/bin/activate"
- Ayuda:
  gcp-scanner --help
========================================================
EOF
}

main() {
  require_cmd apt-get
  require_cmd dpkg
  require_cmd sha256sum
  validate_os
  install_base_packages
  install_powershell_from_github
  install_microburst
  install_gcp_scanner
  print_summary
}

main "$@"
