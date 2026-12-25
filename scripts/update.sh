#!/bin/bash
# ============================================================
#  Pi Home Server — aggiornamento completo
#  Aggiorna: sistema operativo del Pi + engine Docker + container dello stack.
#
#  Uso manuale:                 sudo bash scripts/update.sh
#  Uso schedulato (riavvia se
#  kernel/firmware lo richiede): sudo bash scripts/update.sh --reboot
#
#  Log persistente in: /var/log/pi-home-update.log
# ============================================================
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG="/var/log/pi-home-update.log"
REBOOT_IF_REQUIRED=0
[[ "${1:-}" == "--reboot" ]] && REBOOT_IF_REQUIRED=1

# ── Root richiesto (serve per apt) ───────────────────────────
if [[ $EUID -ne 0 ]]; then
    echo "Esegui come root: sudo bash scripts/update.sh"
    exit 1
fi

# ── Tutto l'output va anche su file di log ───────────────────
exec > >(tee -a "$LOG") 2>&1
echo ""
echo "════════════════════════════════════════════════════════════"
echo "  Pi Home Server — update: $(date '+%Y-%m-%d %H:%M:%S')"
echo "════════════════════════════════════════════════════════════"

export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a          # non chiedere quali servizi riavviare

# ── 0. Backup delle configurazioni ───────────────────────────
# Se una versione nuova rompe qualcosa si torna indietro da qui. Se fallisce
# avvisa backup.sh via ntfy, e l'aggiornamento prosegue comunque.
echo "[0/5] Backup prima di aggiornare..."
bash "$REPO_DIR/scripts/backup.sh"

# ── 1. Sistema operativo + engine Docker ─────────────────────
# Il repo apt di Docker è già configurato (install.sh), quindi full-upgrade
# aggiorna sia i pacchetti del Pi OS sia docker-ce/containerd.
fail=0
echo "[1/5] Aggiornamento sistema operativo e Docker engine..."
apt-get update -qq || { echo "  [FAIL] Elenchi dei pacchetti non scaricati"; fail=1; }
apt-get -y \
    -o DPkg::Lock::Timeout=300 \
    -o Dpkg::Options::="--force-confold" \
    -o Dpkg::Options::="--force-confdef" \
    full-upgrade || { echo "  [FAIL] Pacchetti di sistema non aggiornati"; fail=1; }
apt-get -y autoremove --purge
apt-get clean

# Bootloader: da solo il Pi installa unicamente le versioni critiche. Qui si
# prepara l'ultima stabile, scritta al riavvio (uscita 1 = ce n'è una nuova).
eeprom=0
if command -v rpi-eeprom-update >/dev/null; then
    rpi-eeprom-update >/dev/null 2>&1
    [[ $? -eq 1 ]] && rpi-eeprom-update -a && eeprom=1
fi

# ── 2. Container dello stack ─────────────────────────────────
echo "[2/5] Aggiornamento container Docker..."
cd "$REPO_DIR" || { echo "cartella repo non raggiungibile: $REPO_DIR"; exit 1; }
# Se Netdata è attivo va incluso il profilo monitoring, altrimenti il pull lo salta
COMPOSE_ARGS=()
docker ps --format '{{.Names}}' | grep -qx netdata && COMPOSE_ARGS=(--profile monitoring)
docker compose "${COMPOSE_ARGS[@]}" pull || { echo "  [FAIL] Qualche immagine non si è scaricata"; fail=1; }
docker compose "${COMPOSE_ARGS[@]}" up -d --remove-orphans || { echo "  [FAIL] Qualche container non è ripartito"; fail=1; }
# radar-concorsi vive in una cartella sua, accanto a questa: si ricostruisce sulla
# versione più nuova di Python. Se le sue prove falliscono resta acceso com'è.
SERVIZI=(pihole unbound npm)
RADAR="$(dirname "$REPO_DIR")/radar-concorsi"
if [[ -d "$RADAR" ]]; then
    SERVIZI+=(radar-concorsi)
    (cd "$RADAR" && docker compose build --pull && docker compose up -d) || { echo "  [FAIL] radar-concorsi non aggiornato"; fail=1; }
fi

# ── 3. Pulizia file obsoleti ─────────────────────────────────
echo "[3/5] Pulizia file obsoleti..."
# Docker: immagini vecchie/dangling, container fermi, build cache, reti inutilizzate
# (NON tocca i volumi: i dati dello stack sono su bind-mount, restano intatti)
docker system prune -f
# Log di systemd: tieni solo gli ultimi 30 giorni
journalctl --vacuum-time=30d 2>/dev/null || true

# ── 4. Health-check ──────────────────────────────────────────
echo "[4/5] Verifica servizi..."
sleep 10
for c in "${SERVIZI[@]}"; do
    state="$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || echo missing)"
    if [[ "$state" == "true" ]]; then
        echo "  [OK]   container $c attivo"
    else
        echo "  [FAIL] container $c NON attivo (stato: $state)"
        fail=1
    fi
done
# Test di risoluzione DNS attraverso Unbound (il resolver privato)
if docker exec unbound drill -p 5335 @127.0.0.1 cloudflare.com 2>/dev/null | grep -q "rcode: NOERROR"; then
    echo "  [OK]   Unbound risolve i DNS"
else
    echo "  [FAIL] Unbound NON risolve i DNS"
    fail=1
fi
# Liste di Pi-hole: le riscarica lui, la domenica tra le 3 e le 5. Se non è
# successo (Pi spento, container ricreato in quel momento) lo si fa adesso.
gravity() { docker exec pihole pihole-FTL sqlite3 /etc/pihole/gravity.db "$1" 2>/dev/null; }
updated="$(gravity "SELECT value FROM info WHERE property = 'updated'")"
# Il valore arriva dal container: solo cifre, o bash eseguirebbe ciò che contiene
[[ "$updated" =~ ^[0-9]{1,12}$ ]] || updated=0
if (( $(date +%s) - 10#$updated > 2 * 86400 )); then
    echo "  Liste di Pi-hole non aggiornate stanotte: le riscarico..."
    docker exec pihole pihole -g >/dev/null || { echo "  [FAIL] Liste di Pi-hole non aggiornate"; fail=1; }
fi
if [[ $fail -ne 0 ]]; then
    echo "  >>> ATTENZIONE: qualcosa non è andato! Controlla: docker compose logs"
    bash "$REPO_DIR/scripts/notify.sh" "⚠️ Pi Home: update con problemi" \
        "Aggiornamento del $(date '+%d/%m %H:%M'): qualcosa non è andato. Controlla: journalctl -u pi-home-update | grep FAIL" high
fi

# Un'immagine abbandonata non dà errori: resta vecchia in silenzio (a Unbound è
# successo per quasi due anni). Se non esce niente di nuovo da 4 mesi, avvisa.
stale="$(docker ps -q | xargs -r docker inspect -f '{{.Name}} {{.Config.Image}}' | while read -r name image; do
    created="$(docker image inspect -f '{{.Created}}' "$image" 2>/dev/null)"
    days=$(( ($(date +%s) - $(date -d "$created" +%s)) / 86400 ))
    [[ $days -gt 120 ]] && echo "${name#/}: ferma da $days giorni"
done)"
if [[ -n "$stale" ]]; then
    echo "  [WARN] Immagini senza aggiornamenti: $stale"
    bash "$REPO_DIR/scripts/notify.sh" "Pi Home: immagini ferme" \
        "Da oltre 4 mesi non esce una versione nuova. Conviene cercare un'alternativa. $stale" default
fi

# Stessa cosa per una lista di blocco sparita: Pi-hole usa l'ultima copia senza
# dirlo (12 liste su 30 sono rimaste ferme così per mesi). Avvisa dopo 2 settimane.
dead="$(gravity "SELECT address FROM adlist WHERE enabled = 1 AND status IN (3, 4)
    AND coalesce(date_updated, 0) < unixepoch('now', '-14 days')" |
    sed -E 's#://[^/@]*@#://#; s/[?#].*//')"   # via eventuali chiavi: l'avviso esce da casa
if [[ -n "$dead" ]]; then
    echo "  [WARN] Liste di Pi-hole irraggiungibili: $dead"
    bash "$REPO_DIR/scripts/notify.sh" "Pi Home: liste da sostituire" \
        "Pi-hole non riesce più a scaricare queste liste e usa l'ultima copia: $dead" default
fi

# ── 5. Riavvio se richiesto da kernel/firmware ───────────────
# Su Raspberry Pi OS nessuno crea reboot-required quando cambia il kernel:
# confronto quello in uso con il più recente installato dello stesso tipo.
echo "[5/5] Controllo riavvio..."
running="$(uname -r)"
newest="$(find /lib/modules -maxdepth 1 -name "*+${running#*+}" -printf '%f\n' | sort -V | tail -1)"
if [[ $eeprom -eq 1 || -f /var/run/reboot-required || ( -n "$newest" && "$newest" != "$running" ) ]]; then
    if [[ $REBOOT_IF_REQUIRED -eq 1 ]]; then
        echo "  Aggiornamento kernel/firmware: riavvio ora (lo stack riparte da solo)."
        echo "[FINE] $(date '+%H:%M:%S') — reboot in corso"
        bash "$REPO_DIR/scripts/notify.sh" "Pi Home: riavvio post-update" \
            "Aggiornato kernel/firmware, riavvio in corso. Lo stack riparte da solo." default
        /sbin/reboot
        exit 0
    else
        echo "  >>> Riavvio NECESSARIO (kernel/firmware aggiornato)."
        echo "      Riavvia quando vuoi:  sudo reboot"
    fi
else
    echo "  Nessun riavvio necessario."
fi

echo "[FINE] Aggiornamento completato: $(date '+%Y-%m-%d %H:%M:%S')"
[[ $fail -eq 0 ]] && exit 0 || exit 1
