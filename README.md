# Pi Home Server

Stack per **Raspberry Pi 4 (2GB)** — blocco pubblicità, tracking, malware e phishing a livello rete + DNS privato + dashboard e monitoraggio. Tutto in Docker, tutto in un comando.

```
Pi-hole ──────→ blocca ads, tracking, malware e phishing per ogni dispositivo
Unbound ──────→ risolve i DNS localmente, senza passare da Google/Cloudflare
NPM ──────────→ reverse proxy HTTPS con certificato Let's Encrypt
Homepage ─────→ una pagina che dice se è tutto a posto, e se no dove guardare
Uptime Kuma ──→ prova di continuo rete, VPN e siti
Auto-update ──→ aggiorna OS + Docker + container ogni domenica notte (systemd)
Netdata ──────→ dashboard CPU/RAM/rete in tempo reale (opzionale)
Speedtest ────→ speed test automatici con storico (Speedtest Tracker)
```

---

## Indice

- [Requisiti](#requisiti)
- [Installazione rapida](#installazione-rapida)
- [Configurazione](#configurazione)
- [Uso quotidiano](#uso-quotidiano)
- [Dopo l'installazione](#dopo-linstallazione)
- [Liste di blocco](#liste-di-blocco)
- [Uptime Kuma](#3-configura-uptime-kuma)
- [Aggiornamento](#aggiornamento)
- [Troubleshooting](#troubleshooting)
- [Struttura del progetto](#struttura-del-progetto)

---

## Requisiti

| Cosa | Dettaglio |
|---|---|
| Hardware | Raspberry Pi 4 (2GB RAM o più) |
| Sistema operativo | Raspberry Pi OS Lite **64-bit** |
| IP locale fisso | Impostalo nel router (DHCP reservation sull'indirizzo MAC del Pi) |

> **Perché IP fisso?** Il router deve sapere sempre dove trovare il Pi per instradare il DNS. Senza IP fisso, Pi-hole smette di funzionare al primo riavvio del router.

---

## Installazione rapida

```bash
# 1. Clona la repo sul Raspberry Pi
git clone https://github.com/aizenSosuke4099/pi-home-server.git
cd pi-home-server

# 2. Lancia lo script — installa Docker e avvia tutto
sudo bash scripts/install.sh
```

Lo script fa tutto in automatico:
1. Aggiorna il sistema operativo
2. Installa Docker e Docker Compose
3. Chiede di compilare il file `.env` con le tue impostazioni
4. Configura la rotazione dei log dei container
5. Scarica le immagini Docker e avvia i container
6. Importa liste, allowlist e regex deny in Pi-hole

---

## Configurazione

Prima di avviare (o se non hai usato `install.sh`), copia e modifica il file `.env`:

```bash
cp .env.example .env
nano .env
```

| Variabile | Esempio | Descrizione |
|---|---|---|
| `PI_IP` | `192.168.1.40` | IP locale fisso del Raspberry Pi |
| `PIHOLE_PASSWORD` | `miapassword` | Password per Pi-hole (usata anche da Homepage per i widget) |
| `WG_SERVER_URL` | `nome.duckdns.org` | IP pubblico o dominio DuckDNS. `auto` lo rileva da solo |
| `WG_PEERS` | `3` | Numero di client VPN (uno per dispositivo) |
| `DUCKDNS_SUBDOMAIN` | `nome` | Solo il nome, senza `.duckdns.org` |
| `DUCKDNS_TOKEN` | `a7c4d0ad-...` | Token dalla pagina [duckdns.org](https://www.duckdns.org) |

---

## Uso quotidiano

```bash
# Avvia lo stack
sudo docker compose up -d

# Avvia con Netdata (monitoraggio hardware)
sudo docker compose --profile monitoring up -d

# Ferma tutto
sudo docker compose down

# Riavvia un singolo servizio
sudo docker compose restart pihole

# Controlla lo stato dei container
sudo docker compose ps

# Log in tempo reale
sudo docker compose logs -f

# Log di un singolo servizio
sudo docker compose logs -f pihole
```

### Interfacce web

| Servizio | URL | Descrizione |
|---|---|---|
| NPM Admin | `https://npm.<subdomain>.duckdns.org` | Gestione reverse proxy e certificati HTTPS |
| Homepage | `https://home.<subdomain>.duckdns.org` | Dashboard unica con tutti i servizi |
| Pi-hole | `https://pihole.<subdomain>.duckdns.org` | Gestione blocco DNS |
| Uptime Kuma | `https://kuma.<subdomain>.duckdns.org` | Monitoraggio uptime servizi |
| Netdata | `https://netdata.<subdomain>.duckdns.org` | CPU, RAM, temperatura (se attivo) |
| Speedtest Tracker | `https://speedtest.<subdomain>.duckdns.org` | Storico della velocità della linea |

Sostituisci `<IP-del-pi>` con l'indirizzo locale del tuo Raspberry (es. `192.168.1.40`).

Si aprono in casa o con la VPN accesa. Se un nome non risponde c'è sempre l'indirizzo numerico: `81` NPM, `3000` Homepage, `3001` Kuma, `8765` Speedtest, `19999` Netdata.

> **Nota**: se si aprono con Safari e non con Chrome, vedi [Chrome non apre i siti del Pi](#chrome-non-apre-i-siti-del-pi).

### Servizi automatici

| Servizio | Cosa fa |
|---|---|
| **Auto-update** | Ogni domenica alle 6:15 aggiorna sistema operativo, bootloader, engine Docker e container, controlla ogni cosa e riavvia il Pi se serve (vedi [Aggiornamento](#aggiornamento)) |
| **Pi-hole Gravity** | Riscarica le liste di blocco ogni domenica tra le 3 e le 5; se salta, ci pensa l'auto-update |
| **Socket proxy** | Fa leggere a Homepage e Netdata lo stato dei container senza dare loro il controllo di Docker |

Non serve fare nulla, girano da soli.

---

## Dopo l'installazione

### 1. Imposta il DNS sul router

Entra nel pannello del router → cerca "DNS primario" nella sezione DHCP → inserisci l'IP del Raspberry Pi.

In questo modo **tutti i dispositivi della rete** (TV, telefoni, PC) useranno automaticamente Pi-hole senza configurare nulla sui singoli dispositivi.

> ⚠️ **Attenzione all'IPv6:** questo stack lavora in IPv4. Se il router distribuisce anche un **DNS IPv6**, i dispositivi possono aggirare Pi-hole via IPv6 e gli ads ripassano. Nel pannello del router: disabilita il DNS IPv6 (o l'IPv6 del tutto se non ti serve), oppure imposta come DNS IPv6 un indirizzo non risolvente.

### 2. Configura Homepage

Homepage si apre su `http://<IP-del-pi>:3000`. IP e sottodominio nei link vengono presi dal `.env` tramite le variabili `HOMEPAGE_VAR_PI_IP` e `HOMEPAGE_VAR_DUCKDNS`.

Come si legge:

- **La frase in alto** dice se è tutto a posto. È verde solo se ogni container è in salute e non c'è nessun avviso acceso.
- **Prima riga**: come va adesso. Sotto Netdata compaiono gli avvisi accesi, uno per uno: ognuno apre la pagina degli allarmi.
- **Le altre due righe** sono la strada che fanno i dati quando navighi da casa e quando sei fuori. Se un container si ferma, il suo riquadro diventa rosso, dice cosa gli succede e il cavo si spezza lì.
- Ogni riquadro si apre toccandolo ovunque. Sul telefono il gruppo con un problema sale in cima.

I riquadri di Unbound, DuckDNS, WireGuard e NPM leggono i loro numeri da Uptime Kuma: nei campi `uptimeList.12_24` e nei link `/dashboard/12` il `12` è il numero del controllo in Kuma. Se rifai i controlli da zero, aggiornalo in `homepage/config/services.yaml`.

> Il riquadro **Concorsi** legge `radar-concorsi`, che sta in una repo a parte: se non ce l'hai, togli quel gruppo da `homepage/config/services.yaml`.

> Il meteo in `homepage/config/widgets.yaml` punta a Villafranca di Verona — cambia `latitude`/`longitude` con le tue coordinate. Il link "Router" in `bookmarks.yaml` è `192.168.1.254`: correggilo se il tuo gateway è diverso.

### 3. Configura Uptime Kuma

Vai su `http://<IP-del-pi>:3001`, crea un account al primo accesso, poi aggiungi i monitor:

| Gruppo | Monitor | Tipo | Impostazioni |
|---|---|---|---|
| Rete di casa | Linea internet | Ping | `1.1.1.1` |
| | Router | Ping | `192.168.1.254` |
| | Pi-hole | DNS | Hostname: `home.<sub>.duckdns.org`, Server: `172.20.0.2`, Porta: `53`, condizione: il record è l'IP del Pi |
| | Unbound | DNS | Hostname: `google.com`, Server: `172.20.0.3`, Porta: `5335` |
| Da fuori casa | DuckDNS, WireGuard | HTTP(s) - Json Query | URL: `http://172.20.0.5:19999/api/v1/data?chart=docker_local.container_duckdns_health_status&dimensions=healthy&after=-60&points=1&group=max&format=json`, query `data[0][1]`, valore `1` (per l'altro cambia il nome) |
| Siti | uno per ogni nome HTTPS | HTTP(s) | ogni 5 minuti, con l'avviso di scadenza del certificato acceso |

Lo stato di DuckDNS e WireGuard, che non hanno una pagina, Kuma lo chiede a Netdata: dargli accesso a Docker gli farebbe leggere anche le password degli altri container.

Metti **2 tentativi** prima dell'avviso: così il riavvio dell'aggiornamento settimanale non fa partire falsi allarmi.

La pagina di stato (`/status/default`) mostra tutto in una schermata, senza password. Per rendere cliccabili i nomi: Modifica pagina di stato → l'ingranaggio accanto a un nome → mostra il collegamento.

### 4. Configura Nginx Proxy Manager (HTTPS)

Vai su `http://<IP-del-pi>:81` e accedi con le credenziali di default:
- Email: `admin@example.com`
- Password: `changeme`

Cambia subito email e password al primo login.

#### Aggiungere un servizio HTTPS

Per ogni servizio (Pi-hole, Homepage, Kuma, Netdata):

1. **Proxy Hosts** → Add Proxy Host
2. **Domain Names**: `pihole.<subdomain>.duckdns.org`
3. **Forward Hostname**: `pihole` (nome del container)
4. **Forward Port**: `80` (porta interna del container)
5. Tab **SSL** → Request a new SSL Certificate → Force SSL → Save

| Servizio | Domain | Forward Host | Forward Port |
|---|---|---|---|
| Pi-hole | `pihole.<sub>.duckdns.org` | `pihole` | `80` |
| Homepage | `home.<sub>.duckdns.org` | `homepage` | `3000` |
| Uptime Kuma | `kuma.<sub>.duckdns.org` | `uptime-kuma` | `3001` |
| Netdata | `netdata.<sub>.duckdns.org` | `netdata` | `19999` |
| Speedtest Tracker | `speedtest.<sub>.duckdns.org` | `speedtest-tracker` | `80` |
| NPM stesso | `npm.<sub>.duckdns.org` | `127.0.0.1` | `81` |

In **Liste di Accesso** crea «Solo casa e VPN» con tre indirizzi permessi, `192.168.1.0/24` (casa), `172.20.0.0/24` e `10.13.13.0/24` (VPN), e assegnala a ogni sito. Alcune di queste pagine non hanno una password: se un giorno la porta 443 finisse aperta sul router per sbaglio, resterebbero comunque chiuse.

Poi in Pi-hole → **Settings → Local DNS Records** aggiungi ogni nome con l'IP del Pi: così si apre in casa e in VPN senza aprire porte sul router.

> **Nota**: Per i certificati DuckDNS usa la DNS Challenge: SSL → Use a DNS Challenge → DuckDNS → inserisci il tuo token.

### 5. Configura WireGuard

Dopo l'avvio, mostra il QR code per connettere i dispositivi:

```bash
# QR code per il primo dispositivo
sudo docker exec wireguard /app/show-peer peer1

# Per il secondo
sudo docker exec wireguard /app/show-peer peer2
```

Scansiona il QR con l'app **WireGuard** (iOS / Android).

Nella VPN passano solo la casa e le richieste a Pi-hole: il resto esce diretto, quindi il telefono resta veloce anche con la VPN sempre accesa. Due cose da sapere, tutte e due in **Modifica** dentro l'app:

- **Attivazione su richiesta**: accendi «Cellulare» e «Wi-Fi», poi in SSID scegli «Tranne questi SSID» e aggiungi la rete di casa. La VPN si accende da sola quando esci e si spegne quando torni.
- **Tutto da casa** (per esempio nel Wi-Fi di un albergo): scrivi `0.0.0.0/0` in «IP consentiti». È più riservato ma più lento, perché ogni pagina fa il giro da casa.

Per usare WireGuard da fuori casa, apri la porta nel router:

| Campo | Valore |
|---|---|
| Porta | `40959` |
| Protocollo | **UDP** |
| IP destinazione | IP del Pi |

### 6. Port forwarding sul router

Aggiungi un reindirizzamento porte nel pannello del router per WireGuard:
- Porta esterna/interna: `40959`
- Protocollo: `UDP`
- Destinazione: IP del Pi

> ⚠️ **Inoltra dall'esterno solo la `40959/UDP`** (e, solo se usi i certificati Let's Encrypt in HTTP-01, le `80`/`443/TCP`). **Non** esporre mai su Internet i pannelli admin: `81` (NPM), `3000` (Homepage), `3001` (Kuma), `19999` (Netdata). Restano raggiungibili dalla LAN o, da fuori, tramite la VPN WireGuard.

### 7. Speedtest Tracker

Prima di avviarlo serve una chiave dell'app nel `.env`:

```bash
printf '\nSPEEDTEST_APP_KEY=base64:%s\n' "$(openssl rand -base64 32)" >> .env
sudo docker compose up -d speedtest-tracker
```

Apri `http://<IP-del-pi>:8765`, entra con `admin@example.com` / `password` e **cambia subito email e password**. Dalle impostazioni, in **Notifiche**, puoi aggiungere il tuo topic ntfy e una soglia (es. avviso se il download scende sotto i 500 Mbps). Il riquadro in Homepage mostra l'ultima misura da solo.

I grafici si vedono anche senza password (`PUBLIC_DASHBOARD` nel compose), le impostazioni no. Password persa? `sudo docker exec -it -w /app/www speedtest-tracker php artisan app:user-reset-password`.

Fa un test ogni 6 ore (~800 MB di traffico l'uno): per cambiare frequenza modifica `SPEEDTEST_SCHEDULE` nel compose.

### 8. Netdata

Parte con `sudo docker compose --profile monitoring up -d` e non chiede di registrarsi. Misura ogni secondo processore, memoria, disco, rete, temperatura e ogni container. La storia dei grafici resta dopo gli aggiornamenti e i dati vecchi si cancellano da soli.

Se nel `.env` c'è `NTFY_TOPIC`, avvisa sul telefono quando un container è fermo da 5 minuti, quando il Pi supera i 75 °C, riceve poca corrente, finisce la memoria, scende sotto i 1000 megabit (di solito è il cavo di rete) o non si aggiorna da più di 8 giorni, e per gli allarmi di fabbrica (disco pieno, processore, container malati). Per provarlo crea un container che si ferma subito: la notifica arriva dopo 5-6 minuti.

```bash
sudo docker run --name prova-netdata hello-world
sudo docker rm prova-netdata   # dopo aver ricevuto la notifica
```

Gli allarmi di questo Pi sono in `netdata/health.d/pi.conf`, il resto in `netdata/netdata.conf`. Gli avvisi di fabbrica che non mandano notifiche sono spenti: così la Homepage diventa rossa solo per cose che meritano attenzione. Dopo una modifica: `sudo docker restart netdata`.

> ⚠️ In `netdata.conf` i commenti vanno su una riga a parte: in fondo alla riga diventano parte del valore e spengono il modulo.

---

## Liste di blocco

Lo script `setup-adlists.sh` importa **32 liste** da `pihole/adlists.txt`. La scelta è volutamente **snella**: Hagezi Ultimate copre già ads+tracking di decine di liste, quindi qui restano solo quelle che Ultimate *non* include:

| Categoria | Fonti |
|---|---|
| Ads + tracking (catch-all) | Hagezi Ultimate, OISD big |
| Malware / phishing | Hagezi TIF, DandelionSprout, malware-filter (phishing e URLhaus), phishing.army, CyberHost, Firebog RPiList/Prigent |
| Ransomware / crypto / stalkerware | BlocklistProject, Firebog Prigent-Crypto, AssoEchap |
| Scam / fraud / spam | Spam404, durablenapkin, jarelllama, BlocklistProject fraud/scam |
| Telemetria per brand | Hagezi native (Amazon, Apple, Samsung, Huawei, Xiaomi, LG webOS, Win/Office, TikTok) + WindowsSpyBlocker |
| Smart TV / Android / Fire TV | Perflyst SmartTV, Android tracking, Amazon Fire TV |
| DNS bypass (DoH) | Hagezi DoH |

Sono circa **2,9 milioni di domini diversi**, e le liste si aggiornano da sole una volta alla settimana. Se una non si scarica più, Pi-hole continua a usare la copia vecchia senza dirlo: per questo dopo due settimane arriva un avviso ntfy.

> **Perché ~30 e non 51?** Impilare più tier Hagezi (multi+pro+ultimate) o decine di liste-ads sovrapposte **non** aumenta il blocco — Ultimate le contiene già — ma appesantisce la gravity sul Pi 2GB e moltiplica i falsi positivi. Meno ridondanza = stesso blocco reale, Pi più leggero.

Lo stesso script importa anche `pihole/allowlist.txt` (allow esatti) e `pihole/regex-blocklist.txt` (regex deny). Per aggiungere/rimuovere una regola, modifica il file corrispondente e riesegui:

```bash
sudo bash scripts/setup-adlists.sh
```

> Se un sito non funziona, vai su **Query Log** → trova la richiesta bloccata → clicca per aggiungerla alla allowlist.

### Allowlist

Alcuni domini vanno sbloccati perché necessari ai servizi: sono in `pihole/allowlist.txt` (allow esatti) e li importa automaticamente `setup-adlists.sh`. Tra questi: `graph.facebook.com`, `dit.whatsapp.net`, `firetvcaptiveportal.com`, `xp.apple.com`, `firebaseinstallations.googleapis.com`. Ci sono anche le eccezioni a Hagezi Ultimate che altrimenti romperebbero qualcosa (video Mediaset sulle smart TV, Pinterest, accesso a Booking).

Le regex di telemetria che le liste non coprono sono in `pihole/regex-blocklist.txt` (importate come Regex deny).

---

## Aggiornamento

Due comandi, da lanciare dentro la cartella del progetto:

```bash
sudo bash scripts/controlla.sh     # guarda tutto e non cambia niente (meno di un minuto)
```

```bash
sudo bash scripts/update.sh        # aggiorna tutto, poi fa lo stesso controllo
```

**`update.sh`** salva prima le configurazioni con `backup.sh` (cartella `backups/`, ultime 7 copie), poi aggiorna pacchetti di sistema, kernel, bootloader, Docker e i container di **ogni** compose che gira sul Pi, non solo di questo: un progetto nuovo si aggiorna da solo. Le immagini costruite in casa vengono rifatte da zero, librerie comprese. Scarica solo quello che è cambiato, perché Docker Hub concede 100 download all'ora per casa; se il limite è finito prende la stessa immagine dalla copia pubblica di Google (`mirror.gcr.io`), chiedendola con l'impronta di Docker Hub: o è identica o Docker non la accetta. Se la rete inciampa riprova tre volte prima di segnalare un errore. Il log è in `/var/log/pi-home-update.log`. Se serve un riavvio lo segnala e dice perché; a mano non riavvia mai da solo.

**`controlla.sh`** non ha elenchi da tenere aggiornati, scopre da solo quello che c'è:

| Cosa | Cosa controlla |
|---|---|
| Sistema | pacchetti indietro, bloccati o senza più archivio, archivi che non rispondono, versione di Debian, kernel, bootloader, programmi che usano ancora librerie vecchie |
| Programmi messi a mano | quelli che nessun pacchetto possiede, e che quindi nessuno aggiorna |
| Container | accesi, in salute, uguali all'ultima versione pubblicata, previsti ma spariti, avviati a mano, fermi da più di 4 mesi, serie nuove (es. da `2` a `3`) |
| Siti | ogni sito di Nginx Proxy Manager si apre e il certificato si è rinnovato |
| DNS e pubblicità | Unbound risponde, il blocco di Pi-hole è acceso, le liste sono fresche e si scaricano ancora |
| Salute | servizi in errore, disco, scheda SD, alimentazione, aggiornamento automatico acceso, copie recenti, configurazione uguale a GitHub |

`[FAIL]` è da sistemare, `[WARN]` è una scelta da fare con calma. Quello che non riesce a controllare conta come problema, mai come a posto. Dopo ogni aggiornamento i problemi arrivano anche via ntfy.

### Aggiornamento automatico settimanale

Per farlo girare da solo ogni **domenica alle 6:15** (con riavvio automatico se serve — lo stack riparte da solo al boot):

```bash
sudo bash scripts/setup-autoupdate.sh
```

Installa un **systemd timer**. Comandi utili dopo l'installazione:

```bash
systemctl status pi-home-update.timer          # stato e prossima esecuzione
sudo systemctl start pi-home-update.service     # lancia subito un aggiornamento
journalctl -u pi-home-update.service -n 50      # log dell'ultimo run
sudo systemctl disable --now pi-home-update.timer   # disattiva
```

> **Nota sul riavvio:** conviene impostare nel router un DNS secondario (es. il router stesso) oltre al Pi, così durante il breve riavvio la rete non resta senza DNS.

### Rotazione dei log dei container

Per evitare che i log dei container crescano all'infinito, `install.sh` configura la rotazione in `/etc/docker/daemon.json` (max 10MB x3 file per container). Su un'installazione già esistente la attivi con:

```bash
sudo bash scripts/setup-log-rotation.sh
```

Il merge è non distruttivo (mantiene eventuali altre impostazioni del demone) e ricrea i container per applicarla.

> **Limiti di RAM:** ogni container ha un tetto di RAM (`mem_limit` nel compose), per proteggere il Pi da 2GB da uno impazzito. Perché venga davvero applicato, su Raspberry Pi OS può servire abilitare il cgroup memory: aggiungi `cgroup_enable=memory cgroup_memory=1` in fondo (stessa riga) a `/boot/firmware/cmdline.txt` (o `/boot/cmdline.txt` sui sistemi più vecchi) e riavvia.

---

## Backup e ripristino

I dati critici (config NPM, **chiavi WireGuard**, impostazioni Pi-hole, certificati) vivono su SD card: un guasto = tutto perso. Lo script `backup.sh` salva tutti i bind-mount + `.env` in un archivio `tar.gz` datato, con rotazione.

### Backup manuale

```bash
sudo bash scripts/backup.sh
```

Configura nel `.env` destinazione e ritenzione — la destinazione dovrebbe stare su una **USB o un NAS**, non sulla SD stessa (altrimenti non protegge da un guasto della scheda):

```
BACKUP_DEST=/mnt/usb/pi-home-backup
BACKUP_KEEP=7
```

### Backup automatico giornaliero

```bash
sudo bash scripts/setup-backup.sh
```

Installa un systemd timer (ogni giorno alle 03:00, un'ora prima dell'update settimanale → hai sempre un restore point fresco prima degli aggiornamenti).

### Ripristino

```bash
sudo docker compose down                                      # 1. ferma lo stack
sudo tar -xzf /percorso/pi-home-backup-AAAAMMGG-HHMMSS.tar.gz -C ~/pi-home-server   # 2. estrai
sudo docker compose up -d                                     # 3. riavvia
```

> Il backup **esclude** i database rigenerabili di Pi-hole (`gravity.db`, lo storico query FTL): sono grossi e si ricreano da soli. Se accanto c'è `radar-concorsi`, l'archivio contiene anche il suo `.env` e l'ultima copia dei suoi dati, nella cartella `radar-concorsi/`: quelli vanno rimessi al loro posto a mano. Dopo un ripristino, Pi-hole riscarica le liste al primo gravity update — o subito con `sudo docker exec pihole pihole -g`. Il blocco DNS torna identico (liste, allow e regex sono nel backup e nella repo).

---

## Notifiche

Per essere avvisato quando un **aggiornamento o un backup fallisce**, e per gli [allarmi di Netdata](#8-netdata), imposta un topic [ntfy.sh](https://ntfy.sh) nel `.env` e iscriviti dall'app (nessun account richiesto):

```
NTFY_TOPIC=pi-home-un-nome-difficile-da-indovinare
```

Lascialo vuoto per disattivare le notifiche.

---

## Usura della SD card

Pi-hole scrive il query log di continuo: per allungare la vita della SD, `log2ram` tiene `/var/log` in RAM e lo scrive su scheda solo periodicamente.

```bash
sudo bash scripts/setup-log2ram.sh
sudo reboot
```

---

## Troubleshooting

### Pi-hole non risolve i siti (blocca tutto)

Unbound potrebbe non essere partito. Controlla:

```bash
sudo docker compose logs unbound
sudo docker compose restart unbound
```

### Pi-hole non vede le richieste DNS dei dispositivi

Il router non sta usando Pi-hole come DNS. Verifica le impostazioni DNS nel pannello del router (sezione DHCP → DNS primario → IP del Pi).

### Non riesco ad accedere all'interfaccia web

```bash
# Controlla che i container siano running
sudo docker compose ps

# Controlla i log di Pi-hole
sudo docker compose logs pihole

# Verifica che Pi-hole risponda
curl -I http://localhost/admin/
```

### Chrome non apre i siti del Pi

Chrome sceglie il DNS per conto suo: se il Pi non risponde due volte di fila (per esempio mentre si riavvia) passa a quello del router e ci resta. I nomi `duckdns.org` danno "connessione rifiutata" e la pubblicità non viene più bloccata. Sul Mac basta fargli usare il DNS del sistema:

```bash
defaults write com.google.Chrome BuiltInDnsClientEnabled -bool false
```

Nel menu di Chrome può comparire "Gestito dalla tua organizzazione": è normale. Per tornare indietro: `defaults delete com.google.Chrome BuiltInDnsClientEnabled`.

Sugli indirizzi numerici invece Chrome può forzare HTTPS: usa il nome, oppure disabilita "HTTPS Upgrades" in `chrome://flags`.

### Homepage mostra "Host validation failed"

Verifica che `PI_IP` nel `.env` corrisponda all'IP del tuo Pi. Dopo aver corretto, riavvia con `sudo docker compose up -d`.

### Permessi negati su git pull

Docker crea file come root. Risolvi con:

```bash
sudo chown -R pi:pi ~/pi-home-server
git stash
git pull
```

---

## Struttura del progetto

```
pi-home-server/
|
├── docker-compose.yml       <- definizione dell'intero stack
├── .env.example             <- template variabili (copia in .env)
├── .gitignore               <- esclude .env e dati runtime
|
├── unbound/
│   └── unbound.conf         <- configurazione DNS resolver locale
|
├── pihole/
│   ├── adlists.txt          <- 32 liste di blocco pre-configurate
│   ├── regex-blocklist.txt  <- regex deny per telemetria e tracking
│   ├── allowlist.txt        <- domini sbloccati (Facebook, Fire TV)
│   └── etc-pihole/          <- dati Pi-hole (generati al primo avvio, gitignored)
|
├── homepage/
│   └── config/              <- i riquadri (services.yaml) e l'aspetto (custom.css)
|
├── npm/
│   ├── data/                <- config NPM (gitignored)
│   └── letsencrypt/         <- certificati SSL (gitignored)
|
├── uptime-kuma/
│   └── data/                <- dati Uptime Kuma (gitignored)
|
├── netdata/
│   ├── netdata.conf         <- cosa misurare
│   ├── health.d/pi.conf     <- allarmi di questo Pi
│   ├── health_alarm_notify.conf <- allarmi su ntfy
│   └── go.d.conf, go.d/     <- stato dei container e data dell'ultimo aggiornamento
|
└── scripts/
    ├── install.sh           <- installazione completa (Docker + avvio stack)
    ├── setup-adlists.sh     <- importa liste + allowlist + regex in Pi-hole
    ├── setup-autoupdate.sh  <- installa l'aggiornamento automatico settimanale
    ├── setup-backup.sh      <- installa il backup automatico giornaliero
    ├── setup-log-rotation.sh<- limita i log dei container (10MB x3 ciascuno)
    ├── setup-log2ram.sh     <- riduce l'usura della SD (log in RAM)
    ├── backup.sh            <- backup dei dati persistenti (tar.gz, con rotazione)
    ├── notify.sh            <- notifiche via ntfy (usato da update, controllo e backup)
    ├── controlla.sh         <- controlla tutto senza cambiare niente
    ├── versioni.py          <- chiede ai registri l'ultima versione di un'immagine
    └── update.sh            <- aggiorna OS + Docker engine + container, poi controlla tutto
```

---

## Come funziona

```
Dispositivo -> Router -> Pi-hole -> Unbound -> Internet
                            |
                      blocca ads, tracking,       Browser -> NPM (443) -> Servizio
                      malware e phishing                      |
                      prima che partano              HTTPS con Let's Encrypt
```

1. Il **router** manda tutte le richieste DNS al Pi
2. **Pi-hole** controlla se il dominio e' in una delle liste di blocco → se si, blocca
3. Se non e' bloccato, passa la richiesta a **Unbound**
4. **Unbound** risolve direttamente i DNS interrogando i root server, senza passare da Google o Cloudflare
5. L'**auto-update** settimanale tiene aggiornati OS, Docker e container
6. **Homepage** mostra lo stato di tutti i servizi in una dashboard unica
