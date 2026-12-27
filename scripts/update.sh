#!/bin/bash
# ============================================================
#  Pi Home Server — aggiornamento completo
#  Aggiorna: sistema operativo del Pi, bootloader, engine Docker e tutti i container,
#  poi controlla ogni cosa con scripts/controlla.sh.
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
problemi=""
ko() { echo "  [FAIL] $1"; problemi+="- $1"$'\n'; }
# Internet o un sito che inciampano per un momento non sono un guasto: tre tentativi
riprova() {
    local n
    for n in 1 2 3; do
        "$@" && return 0
        [[ $n -lt 3 ]] && { echo "  Non è riuscito, riprovo fra 30 secondi ($n di 3)..."; sleep "${ATTESA:-30}"; }
    done
    return 1
}
echo "[1/5] Aggiornamento sistema operativo e Docker engine..."
apt-get update -qq -o Acquire::Retries=3      # se un archivio non risponde lo dice il controllo finale
riprova apt-get -y \
    -o DPkg::Lock::Timeout=300 \
    -o Acquire::Retries=3 \
    -o Dpkg::Options::="--force-confold" \
    -o Dpkg::Options::="--force-confdef" \
    full-upgrade || ko "Pacchetti di sistema non aggiornati"
apt-get -y autoremove --purge
apt-get clean

# Bootloader: da solo il Pi installa unicamente le versioni critiche. Qui si
# prepara l'ultima stabile, scritta al riavvio (uscita 1 = ce n'è una nuova).
if command -v rpi-eeprom-update >/dev/null; then
    rpi-eeprom-update >/dev/null 2>&1
    [[ $? -eq 1 ]] && rpi-eeprom-update -a
fi

# ── 2. Container ─────────────────────────────────────────────
# Tutti i compose nelle cartelle accanto a questa, non solo questo: un progetto nuovo si
# aggiorna da solo. Di ognuno, i servizi previsti più i facoltativi già installati (Netdata).
echo "[2/5] Aggiornamento container Docker..."
for _ in {1..30}; do docker info >/dev/null 2>&1 && break; sleep 2; done   # se si è appena aggiornato, sta ripartendo
# Si scarica solo quello che è cambiato: Docker Hub conta i download (100 all'ora per casa) e, a
# limite finito, rifiuta anche di confrontare. Se rifiuta, Google tiene una copia pubblica delle
# stesse immagini: la si chiede con l'impronta di Docker Hub, quindi o è identica o non entra.
scarica() {
    local immagine="$1" impronta="$2" copia
    if [[ "$impronta" == sha256:* ]] &&
        docker image inspect -f '{{json .RepoDigests}}' "$immagine" 2>/dev/null | grep -qF "$impronta"; then return 0; fi
    echo "  $immagine: scarico la versione nuova"
    docker pull -q "$immagine" </dev/null && return 0
    # La copia c'è solo per Docker Hub: gli altri registri hanno il loro indirizzo davanti (es. ghcr.io/)
    [[ "$impronta" == sha256:* && ! "$immagine" =~ ^[^/:]+\.[^/]+/ ]] || return 1
    copia="${immagine%:*}"; [[ "$copia" == */* ]] || copia="library/$copia"
    copia="mirror.gcr.io/$copia@$impronta"
    echo "  $immagine: Docker Hub rifiuta, la prendo dalla copia di Google"
    docker pull -q "$copia" </dev/null && docker tag "$copia" "$immagine" && docker image rm "$copia" >/dev/null
}
for f in "$(dirname "$REPO_DIR")"/*/{docker-compose,compose}.y*ml; do
    [[ -f "$f" ]] || continue
    # Un progetto mai avviato non si accende da solo. Conta il file da cui sono nati i container,
    # non il nome del progetto: quello un compose scaricato in giro potrebbe copiarlo
    [[ "$f" == "$REPO_DIR"/* || -n "$(docker ps -aq --filter "label=com.docker.compose.project.config_files=$f")" ]] || continue
    progetto="$(basename "$(dirname "$f")")"
    echo "  $progetto"
    mapfile -t servizi < <({
        docker compose -f "$f" config --services
        docker compose -f "$f" --profile '*' ps -a --services
    } | sort -u)
    compose() { docker compose -f "$f" --profile '*' "$@" "${servizi[@]}"; }
    while read -r immagine impronta; do
        riprova scarica "$immagine" "$impronta" || ko "$immagine: non si è scaricata"
    done < <(python3 "$REPO_DIR/scripts/versioni.py" --elenco "$f" "${servizi[@]}" |
        xargs -r -d '\n' python3 "$REPO_DIR/scripts/versioni.py")
    # Le immagini costruite qui si rifanno da zero, o le librerie dentro resterebbero quelle
    # della volta prima. Se la costruzione o le prove falliscono resta accesa la versione vecchia.
    riprova compose build --no-cache || ko "$progetto: costruzione non riuscita, resta la versione di prima"
    riprova compose up -d --remove-orphans || ko "$progetto: qualche container non è ripartito"
done

# ── 3. Pulizia file obsoleti ─────────────────────────────────
echo "[3/5] Pulizia file obsoleti..."
# Docker: immagini vecchie/dangling, container fermi, build cache, reti inutilizzate
# (NON tocca i volumi: i dati dello stack sono su bind-mount, restano intatti)
docker system prune -f
# Log di systemd: tieni solo gli ultimi 30 giorni
journalctl --vacuum-time=30d 2>/dev/null || true

# ── 4. Controllo di tutto ────────────────────────────────────
# Liste di Pi-hole: le riscarica lui, la domenica tra le 3 e le 5. Se non è
# successo (Pi spento, container ricreato in quel momento) lo si fa adesso.
echo "[4/5] Controllo di tutto..."
updated="$(docker exec pihole pihole-FTL sqlite3 /etc/pihole/gravity.db "SELECT value FROM info WHERE property = 'updated'" 2>/dev/null)"
# Il valore arriva dal container: solo cifre, o bash eseguirebbe ciò che contiene
[[ "$updated" =~ ^[0-9]{1,12}$ ]] || updated=0
if (( $(date +%s) - 10#$updated > 2 * 86400 )); then
    echo "  Liste di Pi-hole non aggiornate stanotte: le riscarico..."
    riprova docker exec pihole pihole -g >/dev/null || ko "Liste di Pi-hole non aggiornate"
fi
PROBLEMI="$problemi" bash "$REPO_DIR/scripts/controlla.sh" --avvisa
esito=$?
if [[ ! $esito =~ ^(0|10|20|30)$ ]]; then
    echo "  [FAIL] Il controllo si è interrotto a metà (uscita $esito)"
    bash "$REPO_DIR/scripts/notify.sh" "⚠️ Pi Home: controllo interrotto" \
        "L'aggiornamento è finito ma il controllo si è fermato a metà. Dettagli in $LOG" high
fi

# ── 5. Riavvio, se il controllo dice che serve ───────────────
echo "[5/5] Controllo riavvio..."
if [[ $esito -eq 20 || $esito -eq 30 ]]; then
    if [[ $REBOOT_IF_REQUIRED -eq 1 ]]; then
        echo "  Riavvio ora (lo stack riparte da solo)."
        echo "[FINE] $(date '+%H:%M:%S') — reboot in corso"
        bash "$REPO_DIR/scripts/notify.sh" "Pi Home: riavvio post-update" \
            "Aggiornamento finito, riavvio in corso. Lo stack riparte da solo." default
        /sbin/reboot
        exit 0
    else
        echo "  >>> Riavvio NECESSARIO (il motivo è scritto qui sopra)."
        echo "      Riavvia quando vuoi:  sudo reboot"
    fi
else
    echo "  Nessun riavvio necessario."
fi

echo "[FINE] Aggiornamento completato: $(date '+%Y-%m-%d %H:%M:%S')"
[[ $esito -eq 0 || $esito -eq 20 ]]          # uscita 0 solo se è tutto a posto
