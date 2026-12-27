#!/bin/bash
# ============================================================
#  Pi Home Server — controllo completo: guarda tutto, non cambia niente
#
#  Sistema, kernel, bootloader, programmi messi a mano, ogni container, ogni sito
#  col suo certificato, DNS, liste di Pi-hole, copie e salute del Pi.
#  Qui non ci sono elenchi da tenere aggiornati: le cose si scoprono da sole, così
#  quello che si aggiunge domani viene controllato senza toccare questo file.
#  Quello che non si riesce a controllare conta come problema, mai come a posto.
#
#  Uso:  sudo bash scripts/controlla.sh            # solo a schermo
#        sudo bash scripts/controlla.sh --avvisa   # manda i problemi anche via ntfy
#  Esce con 0 = a posto, 10 = problemi, 20 = serve un riavvio, 30 = tutti e due.
#  Qualunque altro numero vuol dire che si è interrotto a metà.
# ============================================================
set -uo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Esegui come root: sudo bash scripts/controlla.sh"
    exit 1
fi

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROPRIETARIO="$(stat -c %U "$REPO_DIR")"
OGGI="$(date +%s)"

fatti=0
rotti="${PROBLEMI:-}"      # update.sh passa di qui quello che non gli è riuscito
decisioni=""
riavvii=""
ok()      { echo "  [OK]   $1"; fatti=$((fatti + 1)); }
ko()      { echo "  [FAIL] $1"; rotti+="- $1"$'\n'; }
avviso()  { echo "  [WARN] $1"; decisioni+="- $1"$'\n'; }
riavvio() { echo "  [RIAVVIO] $1"; riavvii+="- $1"$'\n'; }
# Giorni passati da una data. Se la data manca il risultato è enorme, quindi un problema
giorni()  { local s; s="$(date -d "${1:-1970-01-01}" +%s 2>/dev/null || echo 0)"; echo $(( (OGGI - s) / 86400 )); }

# ── Sistema ──────────────────────────────────────────────────
echo "Sistema"
apt-get update -qq -o APT::Update::Error-Mode=any -o Acquire::Retries=3 >/dev/null 2>&1 ||
    ko "Un archivio di pacchetti non risponde (quale lo dice: sudo apt update)"
if simulazione="$(apt-get -s full-upgrade 2>/dev/null)"; then
    indietro="$(awk '/^Inst /{print $2}' <<<"$simulazione")"
    if [[ -z "$indietro" ]]; then
        ok "Pacchetti: $(dpkg-query -W | wc -l) installati, tutti all'ultima versione"
    else
        ko "Pacchetti da aggiornare: $(wc -l <<<"$indietro") ($(head -8 <<<"$indietro" | xargs))"
    fi
else
    ko "apt non riesce a dire quali pacchetti sono da aggiornare"
fi
[[ -n "$(dpkg --audit)" ]] && ko "Pacchetti installati a metà (quali: sudo dpkg --audit)"
bloccati="$(apt-mark showhold | xargs)"
[[ -n "$bloccati" ]] && avviso "Pacchetti bloccati a mano: $bloccati"
# I kernel vecchi restano installati apposta, per poter tornare indietro
orfani="$(apt list '?obsolete' 2>/dev/null | sed -n 's#/.*##p' | grep -v '^linux-' | xargs)"
[[ -n "$orfani" ]] && avviso "Pacchetti che nessun archivio aggiorna più: $orfani"

# shellcheck disable=SC1091
. /etc/os-release
stabile="$(awk -F, -v oggi="$(date +%F)" '$5 != "" && $5 <= oggi {s = $3} END {print s}' /usr/share/distro-info/debian.csv 2>/dev/null)"
if [[ -n "$stabile" && "$stabile" != "${VERSION_CODENAME:-}" ]]; then
    avviso "È uscita Debian $stabile: qui c'è ancora ${VERSION_CODENAME:-?}, il passaggio si fa a mano"
else
    ok "${PRETTY_NAME:-Sistema}: è l'ultima versione stabile"
fi

# Nessuno segnala da solo che il kernel è cambiato: si confronta quello in uso con
# il più recente installato dello stesso tipo
in_uso="$(uname -r)"
nuovo="$(find /lib/modules -maxdepth 1 -name "*+${in_uso#*+}" -printf '%f\n' | sort -V | tail -1)"
if [[ -n "$nuovo" && "$nuovo" != "$in_uso" ]]; then
    riavvio "Kernel $nuovo installato, ma è ancora in uso $in_uso"
else
    ok "Kernel $in_uso, il più recente installato"
fi
[[ -f /var/run/reboot-required ]] && riavvio "Lo chiede il sistema"
# Un programma acceso continua a usare la libreria vecchia anche dopo che è stata aggiornata
vecchi="$(grep -lsE ' /(usr/)?lib/.*\.so[^ ]* \(deleted\)$' /proc/[0-9]*/maps | cut -d/ -f3 |
    while read -r p; do cat "/proc/$p/comm" 2>/dev/null; done | sort -u | xargs)"
[[ -n "$vecchi" ]] && riavvio "Usano ancora librerie vecchie: $vecchi"

if command -v rpi-eeprom-update >/dev/null; then
    if compgen -G '/boot/firmware/pieeprom.upd' >/dev/null; then
        riavvio "Bootloader nuovo pronto da scrivere"
    else
        rpi-eeprom-update >/dev/null 2>&1
        case $? in
            0) ok "Bootloader all'ultima versione stabile" ;;
            1) ko "Bootloader da aggiornare" ;;
            *) ko "Il controllo del bootloader non funziona" ;;
        esac
    fi
fi

# ── Programmi che nessuno aggiorna ───────────────────────────
# I compose sono quelli nelle cartelle accanto a questa. Non si legge dove dicono di stare i
# container: è un'etichetta, un'immagine malevola potrebbe scriverci quello che vuole
mapfile -t COMPOSE < <(ls "$(dirname "$REPO_DIR")"/*/{docker-compose,compose}.y*ml 2>/dev/null)
salta=()
for f in "${COMPOSE[@]}"; do salta+=(-o -path "$(dirname "$f")"); done
a_mano="$(find /usr/local /opt /srv /root /home -xdev \( -name .git -o -name .cache "${salta[@]}" \) -prune -o \
    -type f -perm /111 -print 2>/dev/null | while read -r f; do
        # solo programmi veri (ELF), non script; e solo se nessun pacchetto li possiede
        [[ "$(head -c 4 "$f" | tail -c 3)" == ELF ]] && ! dpkg -S "$f" >/dev/null 2>&1 && echo "$f"
    done
    find /usr/local/lib /root/.local /home/*/.local -maxdepth 5 -name '*.dist-info' -printf '%f (Python)\n' 2>/dev/null)"
if [[ -n "$a_mano" ]]; then
    avviso "Messi a mano, nessuno li aggiorna: $(head -5 <<<"$a_mano" | xargs) (in tutto $(wc -l <<<"$a_mano"))"
else
    ok "Nessun programma messo a mano: tutto arriva dai pacchetti o dai container"
fi

# ── Container ────────────────────────────────────────────────
echo "Container"
docker info >/dev/null 2>&1 || ko "Docker non risponde"
# Appena riavviati hanno bisogno di tempo: fino a 3 minuti e mezzo
for _ in {1..42}; do [[ -n "$(docker ps -q --filter health=starting)" ]] || break; sleep 5; done

# Nome, immagine e origine di ogni container previsto. Si leggono dai file, non dalle etichette
# dei container: quelle le può scrivere chiunque abbia fatto l'immagine
attesi="$(for f in "${COMPOSE[@]}"; do
    docker compose -f "$f" --profile '*' config --format json 2>/dev/null | python3 -c '
import json, sys
c = json.load(sys.stdin); p = c["name"]
for n, s in c["services"].items():
    print(s.get("container_name") or f"{p}-{n}-1", s.get("image") or f"{p}-{n}", "casa" if "build" in s else "registro", sep="|")' 2>/dev/null
done)"
noti="$(cut -d'|' -f1 <<<"$attesi")"
fatte_qui="$(awk -F'|' '$3 == "casa" {print $2}' <<<"$attesi")"          # non stanno in nessun registro
# Le basi (FROM) di quelle costruite in casa: invecchiano anche loro
basi="$(for f in "${COMPOSE[@]}"; do python3 "$REPO_DIR/scripts/versioni.py" --elenco "$f" 2>/dev/null; done |
    grep -vxF "$(cut -d'|' -f2 <<<"$attesi")")"
righe="$(docker ps -aq | xargs -r docker inspect -f '{{.Name}}|{{.Config.Image}}|{{.Image}}|{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}' | sort)"
[[ -n "$righe" && "$(wc -l <<<"$righe")" -eq "$(docker ps -aq | wc -l)" ]] || ko "Qualche container non si riesce a leggere"
declare -A impronta=()
while read -r immagine digest; do
    [[ -n "$immagine" ]] && impronta[$immagine]="$digest"
done < <({ cut -d'|' -f2 <<<"$righe"; echo "$basi"; } | grep . | sort -u | grep -vxF "${fatte_qui:-nessuna}" |
    xargs -r -d '\n' python3 "$REPO_DIR/scripts/versioni.py")

while IFS='|' read -r nome immagine id stato salute; do
    [[ -n "$nome" ]] || continue
    nome="${nome#/}"
    # La pulizia può aver tolto l'immagine da cui è partito: allora vale quella con lo stesso nome,
    # e se è diversa lo dice la simulazione più sotto
    IFS='|' read -r creata scaricata versione < <(for quale in "$id" "$immagine"; do
        docker image inspect -f '{{.Created}}|{{with .RepoDigests}}{{join . " "}}{{end}}|{{with .Config.Labels}}{{index . "org.opencontainers.image.version"}}{{end}}' "$quale" 2>/dev/null
    done | grep -m1 '|')          # se l'immagine non c'è Docker stampa una riga vuota
    eta="$(giorni "${creata:-}")"
    versione="$(tr -cd '[:alnum:]._+-' <<<"${versione:-}")"        # la scrive chi ha fatto l'immagine
    grep -qxF "$nome" <<<"$noti" || avviso "$nome: non è nei compose accanto a questa cartella, quindi nessuno lo aggiorna"
    if [[ "$stato" != running ]]; then
        ko "$nome: non è acceso ($stato)"
    elif [[ -n "$salute" && "$salute" != healthy ]]; then
        ko "$nome: acceso ma non funziona bene ($salute)"
    elif grep -qxF "$immagine" <<<"$fatte_qui"; then          # la rifà update.sh ogni settimana
        if (( eta > 8 )); then ko "$nome: costruito $eta giorni fa, doveva essere rifatto"
        else ok "$nome: costruito $eta giorni fa"; fi
    elif [[ "${impronta[$immagine]:-}" == sparita ]]; then
        ko "$nome: la sua immagine non esiste più ($immagine)"
    elif [[ -z "${impronta[$immagine]:-}" ]]; then
        ko "$nome: non riesco a sapere se c'è una versione nuova ($immagine)"
    elif [[ "${scaricata:-}" != *"${impronta[$immagine]}"* ]]; then
        ko "$nome: è uscita una versione nuova"
    else
        ok "$nome: ${versione:-versione del $(date -d "$creata" +%d/%m/%Y)}, l'ultima"
    fi
    # Un'immagine abbandonata non dà errori: resta vecchia in silenzio (a Unbound è successo per quasi due anni)
    (( eta > 120 )) && avviso "$nome: da $eta giorni non esce niente di nuovo, conviene cercare un'alternativa"
    # Se il compose segue una serie (es. «2-slim»), la serie dopo non arriva da sola
    if [[ "${immagine##*:}" =~ ^([0-9]+)(-.*)?$ ]]; then
        serie=$((BASH_REMATCH[1] + 1))
        [[ "$(python3 "$REPO_DIR/scripts/versioni.py" "${immagine%:*}:$serie${BASH_REMATCH[2]:-}")" == *sha256:* ]] &&
            avviso "$nome: è uscita la versione $serie, il passaggio si fa a mano nel compose"
    fi
done <<<"$righe"

for b in $basi; do
    if [[ "${impronta[$b]:-}" != sha256:* ]]; then ko "$b: non riesco a sapere se c'è una versione nuova"
    elif docker image inspect -f '{{json .RepoDigests}}' "$b" 2>/dev/null | grep -qF "${impronta[$b]}"; then
        ok "$b: base di $(xargs <<<"$fatte_qui"), l'ultima"
    else ko "$b: base di $(xargs <<<"$fatte_qui"), è uscita una versione nuova"; fi
done

# Un container sparito non compare in nessun elenco: si parte da quelli previsti. E uno rimasto
# com'era dopo un cambio di configurazione o di immagine lo scopre una simulazione, che non tocca niente
for f in "${COMPOSE[@]}"; do
    tutti="$(docker compose -f "$f" --profile '*' config --services 2>/dev/null)"
    [[ -n "$tutti" ]] || ko "Non si legge $f"
    previsti="$(docker compose -f "$f" config --services 2>/dev/null)"
    presenti="$(docker compose -f "$f" --profile '*' ps -a --services 2>/dev/null)"
    if [[ -z "$presenti" && "$f" != "$REPO_DIR"/* ]]; then
        avviso "$(basename "$(dirname "$f")"): c'è la configurazione ma nessun container"
        continue
    fi
    for s in $tutti; do
        grep -qx "$s" <<<"$presenti" && continue
        if grep -qx "$s" <<<"$previsti"; then ko "$s: il container non c'è"
        else avviso "$s: è facoltativo e non è installato"; fi
    done
    diversi="$(docker compose -f "$f" --profile '*' --dry-run up -d 2>&1 | sed -nE 's/^ *Container ([^ ]+) +Recreate *$/\1/p' | xargs)"
    [[ -n "$diversi" ]] && ko "Da ricreare, configurazione o immagine sono cambiate: $diversi"
done

# ── Siti ─────────────────────────────────────────────────────
echo "Siti"
mapfile -t siti < <(sed -nE 's/^ *server_name (.*);/\1/p' "$REPO_DIR"/npm/data/nginx/{proxy,redirection}_host/*.conf 2>/dev/null |
    tr ' ' '\n' | grep . | sort -u)
[[ ${#siti[@]} -gt 0 ]] || avviso "In Nginx Proxy Manager non c'è nessun sito"
for s in "${siti[@]}"; do
    breve="${s%%.*}"                               # l'avviso esce di casa: il nome intero no
    codice="$(curl -s -o /dev/null -m 15 -w '%{http_code}' --resolve "$s:443:127.0.0.1" "https://$s/")"
    scade="$(openssl s_client -connect 127.0.0.1:443 -servername "$s" </dev/null 2>/dev/null |
        openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)"
    resta=$(( 0 - $(giorni "${scade:-}") ))
    if [[ "$codice" == 000 ]]; then ko "$breve: non si apre (pagina ferma o certificato non valido)"
    elif (( codice >= 500 )); then ko "$breve: si apre con un errore ($codice)"
    elif (( resta < 10 )); then ko "$breve: il certificato scade fra $resta giorni e non si è rinnovato"
    else ok "$breve: si apre, certificato valido ancora $resta giorni"; fi
done

# ── DNS e pubblicità ─────────────────────────────────────────
echo "DNS e pubblicità"
if docker exec unbound drill -p 5335 @127.0.0.1 cloudflare.com 2>/dev/null | grep -q "rcode: NOERROR"; then
    ok "Unbound trova i siti"
else
    ko "Unbound NON trova i siti"
fi
if [[ "$(docker exec pihole pihole-FTL --config dns.blocking.active 2>/dev/null)" == true ]]; then
    ok "Pi-hole: il blocco è acceso"
else
    ko "Pi-hole: il blocco è spento"
fi
gravity() { docker exec pihole pihole-FTL sqlite3 /etc/pihole/gravity.db "$1" 2>/dev/null; }
data="$(gravity "SELECT value FROM info WHERE property = 'updated'")"
# Il valore arriva dal container: solo cifre, o bash eseguirebbe ciò che contiene
[[ "$data" =~ ^[0-9]{1,12}$ ]] || data=0
eta="$(giorni "@$data")"
if (( eta > 8 )); then ko "Liste di Pi-hole ferme da $eta giorni"
else ok "Liste di Pi-hole: $(gravity "SELECT count(*) FROM adlist WHERE enabled = 1"), scaricate $eta giorni fa"; fi
# Se una lista sparisce Pi-hole usa l'ultima copia senza dirlo (12 su 30 sono rimaste ferme così per mesi)
morte="$(gravity "SELECT address FROM adlist WHERE enabled = 1 AND status IN (3, 4)
    AND coalesce(date_updated, 0) < unixepoch('now', '-14 days')" |
    sed -E 's#://[^/@]*@#://#; s/[?#].*//' | xargs)"        # via eventuali chiavi: l'avviso esce di casa
[[ -n "$morte" ]] && avviso "Liste di Pi-hole che non si scaricano più, da sostituire: $morte"

# ── Salute e automatismi ─────────────────────────────────────
echo "Salute e automatismi"
in_errore="$(systemctl --failed --plain --no-legend | awk '{print $1}' | xargs)"
if [[ -n "$in_errore" ]]; then ko "Servizi in errore: $in_errore"; else ok "Nessun servizio in errore"; fi
disco="$(df --output=pcent / | tail -1 | tr -dc '0-9')"
if (( disco > 85 )); then ko "Disco pieno al $disco%"; else ok "Disco pieno al $disco%"; fi
if journalctl -k -b --no-pager | grep -qE 'I/O error|EXT4-fs error|mmc[0-9].*(error|timeout)'; then
    ko "La scheda SD dà errori: fai subito una copia"
else
    ok "Scheda SD senza errori dall'ultimo avvio"
fi
if command -v vcgencmd >/dev/null; then
    corrente="$(vcgencmd get_throttled | cut -d= -f2)"
    if [[ "$corrente" == 0x0 ]]; then ok "Alimentazione e temperatura a posto dall'ultimo avvio"
    else ko "Dall'ultimo avvio è mancata corrente o il Pi si è scaldato troppo ($corrente)"; fi
fi
if systemctl is-active --quiet pi-home-update.timer; then
    ok "Aggiornamento automatico acceso, il prossimo $(date -d "$(systemctl show -P NextElapseUSecRealtime pi-home-update.timer)" '+%d/%m alle %H:%M')"
else
    ko "L'aggiornamento automatico è spento (si riaccende con setup-autoupdate.sh)"
fi
eta="$(giorni "$(date -r /var/log/pi-home-update.log +%F 2>/dev/null)")"
if (( eta > 8 )); then ko "L'ultimo aggiornamento risulta di $eta giorni fa"; else ok "Ultimo aggiornamento: $eta giorni fa"; fi
copie="$(sed -nE 's/^BACKUP_DEST="?([^"#]*[^"# ]).*/\1/p' "$REPO_DIR/.env" 2>/dev/null | tail -1)"
copia="$(find "${copie:-$REPO_DIR/backups}" -maxdepth 1 -name '*.tar.gz' -printf '%TY-%Tm-%Td\n' 2>/dev/null | sort | tail -1)"
eta="$(giorni "$copia")"
if (( eta > 8 )); then ko "L'ultima copia di sicurezza è vecchia o non c'è"; else ok "Ultima copia di sicurezza: $eta giorni fa"; fi
# Mai git da root: lascerebbe file che l'utente non può più toccare
repo() { sudo -u "$PROPRIETARIO" git -C "$REPO_DIR" "$@" 2>/dev/null; }
if repo fetch -q; then
    dietro="$(repo rev-list --count 'HEAD..@{u}')"
    if [[ "$dietro" != 0 ]]; then avviso "La configurazione è indietro di ${dietro:-?} modifiche rispetto a GitHub: git pull"
    elif [[ -n "$(repo status --porcelain)" ]]; then avviso "Sul Pi ci sono modifiche che su GitHub non risultano: git status"
    else ok "Configurazione uguale a quella su GitHub"; fi
else
    avviso "Non riesco a confrontare la configurazione con GitHub"
fi

# ── Esito ────────────────────────────────────────────────────
echo ""
[[ -n "$rotti" ]]     && printf 'DA SISTEMARE\n%s' "$rotti"
[[ -n "$riavvii" ]]   && printf 'SERVE UN RIAVVIO (sudo reboot)\n%s' "$riavvii"
[[ -n "$decisioni" ]] && printf 'DA DECIDERE CON CALMA\n%s' "$decisioni"
[[ -z "$rotti$riavvii$decisioni" ]] && echo "TUTTO A POSTO"
echo "Controlli superati: $fatti"
if [[ "${1:-}" == --avvisa ]]; then
    [[ -n "$rotti" ]] && bash "$REPO_DIR/scripts/notify.sh" "⚠️ Pi Home: qualcosa non va" "$rotti" high
    [[ -n "$decisioni" ]] && bash "$REPO_DIR/scripts/notify.sh" "Pi Home: da decidere con calma" "$decisioni" default
fi
esito=0
[[ -n "$rotti" ]] && esito=10
[[ -n "$riavvii" ]] && esito=$((esito + 20))
exit $esito
