#!/usr/bin/env python3
"""Chiede ai registri qual è l'ultima versione di un'immagine, senza scaricarla.

Uso:  python3 scripts/versioni.py pihole/pihole:latest ghcr.io/gethomepage/homepage:latest
      python3 scripts/versioni.py --elenco docker-compose.yml [servizi]    # solo i nomi
Con --elenco dice quali immagini un progetto prende dai registri: quelle dei servizi e le basi
(FROM) di quelli costruiti in casa. Senza, per ognuna stampa il nome e l'impronta pubblicata adesso, oppure «sparita» (nel registro
non c'è) o niente (non risponde).
Si può rifare quante volte si vuole: Docker Hub conta i download (100 all'ora per casa), non
le richieste HEAD usate qui. Se il limite è già finito per altri motivi si chiede al suo sito.
"""
import json
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

TIPI = ", ".join("application/vnd." + t for t in (
    "oci.image.index.v1+json", "docker.distribution.manifest.list.v2+json",
    "oci.image.manifest.v1+json", "docker.distribution.manifest.v2+json"))

# Chi può dare il permesso, oltre al registro stesso. Se un domani ne serve un altro il controllo
# dirà «non riesco a sapere se c'è una versione nuova», e si aggiunge qui
PERMESSI = {"auth.docker.io", "ghcr.io"}


class SoloPrevisti(urllib.request.HTTPRedirectHandler):
    """Anche un rinvio vale solo verso quei siti, o basterebbe quello per aggirare la regola."""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        u = urllib.parse.urlsplit(newurl)
        if u.scheme == "https" and u.hostname in PERMESSI:
            return super().redirect_request(req, fp, code, msg, headers, newurl)
        return None                               # urllib lo tratta come un errore


apri = urllib.request.build_opener(SoloPrevisti).open


def testa(url, permesso):
    h = {"Accept": TIPI}
    if permesso:
        h["Authorization"] = "Bearer " + permesso
    with apri(urllib.request.Request(url, method="HEAD", headers=h), timeout=15) as r:
        return r.headers["Docker-Content-Digest"] or ""


def permesso_anonimo(sfida, registro):
    """Il registro risponde «prima fatti dare un permesso, là»: è anonimo, non serve un account."""
    s = dict(re.findall(r'(\w+)="([^"]*)"', sfida or ""))
    u = urllib.parse.urlsplit(s["realm"])          # l'indirizzo lo sceglie chi risponde: non va preso per buono
    if u.scheme != "https" or u.hostname not in PERMESSI | {registro}:
        raise ValueError(s["realm"])
    q = urllib.parse.urlencode({k: s[k] for k in ("service", "scope") if k in s})
    with apri(f"{s['realm']}?{q}", timeout=15) as r:
        d = json.load(r)
    return d.get("token") or d["access_token"]


def dal_sito(resto, serie):
    with apri(f"https://hub.docker.com/v2/repositories/{resto}/tags/{serie}", timeout=15) as r:
        return json.load(r).get("digest") or ""


def impronta(immagine):
    nome, _, serie = immagine.rpartition(":")
    registro, _, resto = nome.partition("/")
    if "." not in registro:                       # senza indirizzo davanti è Docker Hub
        registro, resto = "registry-1.docker.io", nome if "/" in nome else "library/" + nome
    url, permesso = f"https://{registro}/v2/{resto}/manifests/{serie}", ""
    for _ in range(4):                            # ogni tanto un registro inciampa
        try:
            return testa(url, permesso)
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return "sparita"
            try:
                if e.code == 429 and registro.endswith("docker.io"):
                    return dal_sito(resto, serie)
                if e.code == 401 and not permesso:
                    permesso = permesso_anonimo(e.headers["WWW-Authenticate"], registro)
                    continue
            except urllib.error.HTTPError as e2:
                if e2.code == 404:
                    return "sparita"
            except Exception:
                pass
        except Exception:
            pass
        time.sleep(2)
    return ""


def elenco(compose, servizi):
    c = json.loads(subprocess.run(["docker", "compose", "-f", compose, "--profile", "*", "config", "--format", "json"],
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True).stdout)
    trovate = set()
    for nome, s in c["services"].items():
        if servizi and nome not in servizi:
            continue
        b = s.get("build")
        if not b:
            trovate.add(s["image"])
            continue
        fasi = {"scratch"}                        # i nomi dati nello stesso Dockerfile non sono immagini
        testo = (Path(b["context"]) / b.get("dockerfile", "Dockerfile")).read_text()
        for m in re.finditer(r"(?im)^FROM\s+(?:--platform=\S+\s+)?(\S+)(?:\s+AS\s+(\S+))?", testo):
            if m[1] not in fasi:
                trovate.add(m[1])
            fasi.add(m[2])
    return sorted(trovate)


if __name__ == "__main__":
    immagini = sys.argv[1:]
    if immagini[:1] == ["--elenco"]:
        print("\n".join(elenco(immagini[1], immagini[2:])))
        sys.exit()
    with ThreadPoolExecutor(6) as p:
        for i, d in zip(immagini, p.map(impronta, immagini)):
            print(i, d)
