#!/bin/bash

# ==============================================================================
# SCRIPT DE INSTALACIÓN: LABORATORIO PENTESTING CLOUD (Azure & GCP)
# Compatibilidad: Debian 13 (Trixie) / Ubuntu 22.04+
# ==============================================================================

set -e

echo "--- [+] Iniciando actualización de dependencias críticas ---"
sudo apt update && sudo apt install -y git python3 python3-pip python3-venv wget curl libicu-dev libssl-dev

# Crear estructura de carpetas
mkdir -p ~/cloud-tools && cd ~/cloud-tools

# --- 1. INSTALACIÓN DE POWERSHELL (Método Manual Infalible) ---
if ! command -v pwsh &> /dev/null; then
    echo "--- [+] Instalando PowerShell Core (v7.4.1) manualmente ---"
    PWSH_TAR="powershell-7.4.1-linux-x64.tar.gz"
    wget -q https://github.com/PowerShell/PowerShell/releases/download/v7.4.1/$PWSH_TAR
    
    sudo mkdir -p /opt/microsoft/powershell/7
    sudo tar zxf $PWSH_TAR -C /opt/microsoft/powershell/7
    sudo chmod +x /opt/microsoft/powershell/7/pwsh
    
    # Crear enlace simbólico si no existe
    if [ ! -L /usr/bin/pwsh ]; then
        sudo ln -s /opt/microsoft/powershell/7/pwsh /usr/bin/pwsh
    fi
    rm $PWSH_TAR
    echo "[✓] PowerShell instalado correctamente."
else
    echo "[i] PowerShell ya está presente en el sistema."
fi

# --- 2. INSTALACIÓN DE MICROBURST (Azure) ---
echo "--- [+] Configurando MicroBurst ---"
if [ ! -d "MicroBurst" ]; then
    git clone https://github.com/NetSPI/MicroBurst.git
else
    echo "[i] MicroBurst ya está instalado."
fi

# --- 3. INSTALACIÓN DE GCP_SCANNER (GCP) ---
echo "--- [+] Configurando GCP Scanner ---"
if [ ! -d "gcp_scanner" ]; then
    git clone https://github.com/google/gcp_scanner.git
fi

cd gcp_scanner
if [ ! -d "venv" ]; then
    python3 -m venv venv
    source venv/bin/activate
    pip install --upgrade pip
    pip install -r requirements.txt
    deactivate
fi

echo ""
echo "========================================================"
echo "   LABORATORIO CLOUD INSTALADO Y CORREGIDO"
echo "========================================================"
echo "Ruta: ~/cloud-tools"
echo ""
echo "Para iniciar Azure (MicroBurst):"
echo "   pwsh -Command 'Import-Module ~/cloud-tools/MicroBurst/MicroBurst.psm1'"
echo ""
echo "Para iniciar GCP (gcp_scanner):"
echo "   source ~/cloud-tools/gcp_scanner/venv/bin/activate"
echo "========================================================"