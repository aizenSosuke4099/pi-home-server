#!/bin/bash
# ============================================================
#  Pi Home Server — script di installazione
#  Testato su: Raspberry Pi OS Lite (64-bit), Pi 4 2GB
# ============================================================
set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()  { echo -e "${GREEN}[INFO]${NC}  $1"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $1"; }
error() { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# ── 0. Controllo root ────────────────────────────────────────
[[ $EUID -ne 0 ]] && error "Esegui come root: sudo bash install.sh"

# ── 1. Aggiornamento sistema ─────────────────────────────────
info "Aggiornamento pacchetti..."
apt-get update -qq && apt-get upgrade -y -qq

# ── 2. Dipendenze ────────────────────────────────────────────
info "Installazione dipendenze..."
apt-get install -y -qq curl git ca-certificates gnupg lsb-release

# ── 3. Docker ────────────────────────────────────────────────
if ! command -v docker &>/dev/null; then
    info "Installazione Docker..."
    curl -fsSL https://get.docker.com | sh
    [[ -n "$SUDO_USER" ]] && usermod -aG docker "$SUDO_USER"
    info "Docker installato. NOTA: riavvia la sessione per usare docker senza sudo."
else
    info "Docker già installato — skip."
fi

# ── 4. Docker Compose plugin ─────────────────────────────────
if ! docker compose version &>/dev/null; then
    info "Installazione Docker Compose plugin..."
    apt-get install -y -qq docker-compose-plugin
else
    info "Docker Compose già disponibile — skip."
fi

# ── 5. Abilita IP forwarding (necessario per WireGuard) ─────
info "Abilitazione IP forwarding..."
grep -qxF 'net.ipv4.ip_forward=1' /etc/sysctl.conf \
    || echo 'net.ipv4.ip_forward=1' >> /etc/sysctl.conf
sysctl -w net.ipv4.ip_forward=1 -q
# Abilita anche NAT per traffico WireGuard
if ! iptables -t nat -C POSTROUTING -s 10.13.13.0/24 -o eth0 -j MASQUERADE 2>/dev/null; then
    iptables -t nat -A POSTROUTING -s 10.13.13.0/24 -o eth0 -j MASQUERADE
    info "Regola NAT per WireGuard aggiunta."
fi
# Rendi la regola persistente
if command -v netfilter-persistent &>/dev/null; then
    netfilter-persistent save -q 2>/dev/null || true
else
    apt-get install -y -qq iptables-persistent
    netfilter-persistent save -q 2>/dev/null || true
fi

# ── 6. File .env ────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$SCRIPT_DIR"

if [[ ! -f .env ]]; then
    cp .env.example .env
    chmod 600 .env      # contiene password e token
    warn "File .env creato da .env.example"
    warn "IMPORTANTE: modifica .env con le tue impostazioni prima di continuare!"
    warn "  → nano .env"
    echo ""
    read -rp "Premi INVIO quando hai modificato .env..." _
fi

# Validazione minima del .env
if ! grep -qE '^PIHOLE_PASSWORD=.+' .env || grep -qE '^PIHOLE_PASSWORD=cambia_questa_password$' .env; then
    error "PIHOLE_PASSWORD non impostata nel .env (è ancora il valore di default)."
fi
if ! grep -qE '^PI_IP=.+' .env || grep -qE '^PI_IP=192\.168\.1\.X$' .env; then
    warn "PI_IP non sembra valorizzato nel .env — controlla prima di proseguire."
fi

# ── 7. Avvio stack ───────────────────────────────────────────
# Rotazione log dei container (10MB x3) prima di crearli: nascono già limitati
info "Configurazione rotazione log Docker..."
bash "$SCRIPT_DIR/scripts/setup-log-rotation.sh"

# Pi-hole monta pihole/custom-hosts.txt come FILE su /etc/pihole/custom.list.
# Il file è gitignored: in un clone pulito non esiste e Docker lo creerebbe
# come cartella, rompendo custom.list. Garantiamo che esista come file.
[[ -f pihole/custom-hosts.txt ]] || touch pihole/custom-hosts.txt

info "Avvio dei container..."
docker compose pull -q
docker compose up -d

# ── 8. Importazione liste di blocco ─────────────────────────
info "Configurazione liste di blocco Pi-hole..."
bash "$SCRIPT_DIR/scripts/setup-adlists.sh"

# ── 9. Riepilogo ─────────────────────────────────────────────
echo ""
echo -e "${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║        Installazione completata!         ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}"
echo ""
echo "  Pi-hole admin:  http://$(hostname -I | awk '{print $1}')/admin"
echo "  Homepage:       http://$(hostname -I | awk '{print $1}'):3000"
echo "  Uptime Kuma:    http://$(hostname -I | awk '{print $1}'):3001"
echo "  Netdata:        http://$(hostname -I | awk '{print $1}'):19999  (se attivo)"
echo "  WireGuard QR:   sudo docker exec wireguard /app/show-peer <nome>"
echo ""
info "Imposta il DNS del router su: $(hostname -I | awk '{print $1}')"
echo ""
info "Opzionali consigliati (vedi README):"
echo "  Auto-update settimanale:   sudo bash scripts/setup-autoupdate.sh"
echo "  Backup giornaliero:        sudo bash scripts/setup-backup.sh"
echo "  Meno usura SD (log2ram):   sudo bash scripts/setup-log2ram.sh"
