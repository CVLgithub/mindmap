<img src="assets/icon.svg" width="64" height="64" alt="">

# Mindmap

Eine ruhige, selbst gehostete Mindmap-Anwendung für Web (iPhone-PWA & Desktop) und macOS 10.15 Catalina. Alle Mindmaps liegen ohne Datenbank direkt als menschenlesbare Dateien (`map.json` + automatisch erzeugte `map.md`) auf der Platte — ohne Login, ohne CDN und ohne Telemetrie.

## Architektur

```text
mindmap/
├── packages/core/   # Browser- und Node-freies Kernpaket (@mindmap/core): Datenmodell, Baum-Operationen, Layout, Undo/Redo, Formeln, Markdown & Freeplane (.mm)
├── apps/server/     # Fastify-REST-API (@mindmap/server), atomare Dateispeicherung, Assets, Paperless-Read-Only-Proxy, Suchindex, ZIP-Export, .history/ & .trash/
├── apps/web/        # React/Vite-Web-PWA (iPhone & Desktop, lokales Inter & KaTeX, SVG-Skizzen, Gliederung, PNG/PDF-Export, Safari-15-kompatibel)
└── macos/           # Native macOS-App für 10.15 Catalina (AppKit + CoreGraphics, x86_64, eigene Controls ohne Aqua/SwiftUI/Concurrency)
```

**Warum Node.js + TypeScript/Fastify als Backend?** Node.js mit TypeScript und Fastify teilt das browserfreie Kernpaket `@mindmap/core` direkt zwischen Server, Web-App und einer späteren Expo-App bei rund 100 MB RAM (Grenze im Container 256 MB) und minimalem Wartungsaufwand.

## Installation & Betrieb (Docker Compose)

Voraussetzung sind Docker und Docker Compose v2 auf dem Host (z. B. dem Lifebook).

1. Umgebungsvariablen anlegen:

   ```bash
   cp .env.example .env
   ```

   Prüfe bei Bedarf `.env`:
   - `PORT` (Standard `8109`) und `DATA_DIR_HOST` (Standard `./daten`)
   - `MINDMAP_ALLOWED_HOSTS` (Standard `mindmap.pi`): kommagetrennte Liste der erlaubten HTTP-Hostnamen gegen DNS-Rebinding (gilt für Lesen und Schreiben). `localhost` und reine IP-Adressen (IPv4/IPv6, z. B. der Docker-Healthcheck auf `127.0.0.1`) sind immer erlaubt. Wenn du Mindmap über einen weiteren oder anderen Hostnamen aufrufst (z. B. eine Tailscale-Adresse wie `mindmap.example.ts.net`), trage ihn hier mit ein (`MINDMAP_ALLOWED_HOSTS=mindmap.pi,mindmap.example.ts.net`), sonst lehnt der Server Anfragen mit `403` ab.
   - `CADDY_ROOT_CA_HOST`: zeigt standardmäßig auf `/usr/local/share/ca-certificates/caddy-pi-root.crt` und wird schreibgeschützt nach `/certs/caddy-pi-root.crt` gemountet (`NODE_EXTRA_CA_CERTS`), damit der Server internen `*.pi`-Zertifikaten vertraut (z. B. für die Paperless-Anbindung ohne TLS-Prüfung abzuschalten). Gibt es diese Datei bei dir nicht, trage vor dem ersten Start `CADDY_ROOT_CA_HOST=/dev/null` ein. Sonst legt Docker an ihrer Stelle einen leeren Ordner an, der `root` gehört.
   - `PAPERLESS_URL` / `PAPERLESS_TOKEN`: optional für die schreibgeschützte Paperless-ngx-Dokumentensuche (Token steht niemals im Code oder Repository; ist Paperless nicht erreichbar, läuft alles andere normal weiter).

2. Datenordner anlegen und Container starten. Den Ordner nicht Docker überlassen: Dann gehört er `root`, und der Server (Benutzer-ID `1000`) kann nicht hineinschreiben.

   ```bash
   mkdir -p daten
   docker compose up -d --build
   ```

   Startet der Container immer wieder neu und steht im Protokoll „Der Datenordner /data ist für den Server nicht beschreibbar“, hilft `sudo chown -R 1000:1000 daten`. Das gilt auch, wenn dein Benutzer auf dem Rechner eine andere ID als `1000` hat (`id -u`).

3. Erreichbarkeit und Healthcheck prüfen:

   ```bash
   curl -s http://127.0.0.1:8109/api/health
   # Erwartete Antwort: {"status":"ok","formatVersion":1}
   ```

Der Container läuft als Non-Root-Benutzer (`node`, UID `1000`), hat ein Speicherlimit von `256m` und liefert das gebaute Frontend direkt mit aus. Eine Mindmap, die nicht in den Speicher passt (gemessen ab etwa 11 MB oder 30.000 Knoten mit Zeichen außerhalb von Latin-1), lehnt der Server beim Speichern mit einer Meldung ab. Die Grenze wächst mit `--max-old-space-size` im `Dockerfile`.

## Caddy- & Pi-hole-Einrichtung (zum Einfügen)

### 1. Port dokumentieren

Trage Port `8109` in `~/services/dockerCompose/ports.txt` für Mindmap (Lifebook) ein.

### 2. Caddy-Eintrag (`Caddyfile` auf dem Raspberry Pi)

Hole im Caddy-Projekt wie gewohnt zuerst den aktuellen Stand (`./caddy-pi pull`) und füge folgenden Block in die `Caddyfile` ein:

```caddyfile
# -- Mindmap: läuft auf dem Lifebook, Port 8109 --
# Ohne Anmeldung, deshalb nur über Tailscale und nicht aus dem Heimnetz.
mindmap.pi {
    tls internal
    @nicht_tailscale not remote_ip 100.64.0.0/10 fd7a:115c:a1e0::/48
    respond @nicht_tailscale "Nur über Tailscale erreichbar" 403
    reverse_proxy <SERVER-TAILSCALE-IP>:8109
}
```

Der Server nimmt Anfragen nur für Hostnamen an, die in `MINDMAP_ALLOWED_HOSTS` stehen (Vorgabe `mindmap.pi`; `localhost` und reine IP-Adressen sind immer erlaubt), und Änderungen zusätzlich nur von seiner eigenen Seite (`Host` vs. Browser-`Origin`). Caddy gibt den ursprünglichen `Host` von sich aus weiter. Ein anderer Proxy muss `Host` samt Port unverändert durchreichen (nginx: `proxy_set_header Host $http_host;`, nicht `$host`), sonst lehnt der Server Anfragen mit `403` ab.

Danach prüfen und ausrollen:

```bash
./caddy-pi diff
./caddy-pi check
./caddy-pi deploy
```

### 3. Pi-hole-DNS-Eintrag

Aktualisiere die lokalen DNS-Einträge im Pi-hole über das Caddy-Skript:

```bash
./caddy-pi hosts --dry-run
./caddy-pi hosts
```

Falls du den Eintrag manuell in Pi-hole pflegst: unter **Local DNS → DNS Records** die Domain `mindmap.pi` auf `<CADDY-HOST-IP>` (Caddy auf dem Pi) zeigen lassen.

Anschließend kurz über HTTPS prüfen:

```bash
curl -sk -o /dev/null -w '%{http_code}\n' https://mindmap.pi/api/health
# Erwartet: 200
```

## Auf dem iPhone ohne Netz starten

Die Web-App lässt sich in Safari über „Teilen → Zum Home-Bildschirm“ ablegen. Danach startet sie auch ohne Verbindung: Übersicht und schon einmal geöffnete Mindmaps sind da, neue Mindmaps und Schnellnotizen werden später übertragen. War die App vor weniger als 30 Minuten in einer Mindmap offen, geht es dort weiter.

Safari erlaubt das nur über **HTTPS mit einem Zertifikat, dem das iPhone vertraut**. Mit `tls internal` stellt Caddy das Zertifikat selbst aus. Dafür einmal je Gerät:

1. Das Stammzertifikat von Caddy (`pki/authorities/local/root.crt` im Datenordner von Caddy) auf das iPhone bringen, zum Beispiel per AirDrop, und das Profil unter „Einstellungen → Allgemein → VPN und Geräteverwaltung“ installieren.
2. Unter „Einstellungen → Allgemein → Info → Zertifikatsvertrauenseinstellungen“ das Zertifikat einschalten.
3. Die Adresse in Safari öffnen. Es darf keine Zertifikatswarnung mehr erscheinen. (`curl -k` prüft das nicht, es ignoriert das Zertifikat.)

Ohne HTTPS läuft die App wie bisher, sie braucht dann beim Start den Server. Eine neue Version gilt ab dem nächsten Start der App, nie mitten beim Schreiben.

## Update

```bash
git pull && docker compose up -d --build
```

Deine Mindmaps liegen im Host-Volume (`./daten`) und bleiben bei Updates unangetastet. Falls du Mindmap nicht nur über `mindmap.pi`, `localhost` oder eine IP-Adresse aufrufst (z. B. über eine eigene Domain oder Tailscale-Adresse), trage den Hostnamen vor dem Neustart in `.env` unter `MINDMAP_ALLOWED_HOSTS` ein (z. B. `MINDMAP_ALLOWED_HOSTS=mindmap.pi,mindmap.example.ts.net`).

## Sicherung und Wiederherstellung

Da keine Datenbank verwendet wird, reicht eine einfache Dateisicherung des Datenordners (`./daten`, im Container `/data`). Jeder Schreibvorgang erfolgt atomar (`fsync` + `rename`), sodass Backups auch im laufenden Betrieb konsistent bleiben.

### Backup erstellen

- **Per `tar`:**
  ```bash
  tar -czf mindmap-backup-$(date +%F).tar.gz daten/
  ```
- **Per `rsync`:**
  ```bash
  rsync -a --delete daten/ /ziel/pfad/mindmap-backup/
  ```
- **Über Backrest:** Nimm den Pfad zu `daten/` einfach als Quelle in deinen bestehenden Backrest-Plan auf.

### Wiederherstellung

- **Gesamten Bestand wiederherstellen:** Container stoppen (`docker compose stop`), `daten/` aus dem Backup zurückspielen und Container wieder starten (`docker compose start`).
- **Einzelne Mindmap wiederherstellen:** Kopiere einfach den gewünschten Map-Ordner `daten/<id>/` aus dem Backup zurück in deinen `daten/`-Ordner. Da der Server direkt aus dem Dateisystem liest, erscheint die Map sofort wieder in der Übersicht.
- **Eingebauter Schutz im Alltag:**
  - **Versionsverlauf (`.history/`):** Vor jedem Speichern sichert der Server die vorherige `map.json` in `daten/<id>/.history/` (ausgedünnt über 30 Tage, siehe FORMAT.md § 5). Ältere Stände lassen sich direkt über die API (`POST /api/maps/<id>/history/<versionId>/restore`) oder manuell durch Kopieren einer Datei aus `.history/` nach `map.json` wiederherstellen.
  - **Papierkorb (`.trash/`):** Gelöschte Maps landen zuerst in `daten/.trash/` und können in der App wiederhergestellt werden. Erst beim endgültigen Löschen im Papierkorb werden die Dateien entfernt.
  - **Lesbarkeit ohne App:** In jedem Map-Ordner liegt eine automatisch aktualisierte `map.md`, die sich mit jedem Texteditor oder Markdown-Viewer öffnen lässt.

## macOS-Catalina-App (`macos/`)

Für ältere Intel-Macs (macOS 10.15 Catalina, `x86_64`) liegt unter `macos/` eine native AppKit-App ohne SwiftUI und ohne Swift Concurrency.

### Build & Download über GitHub Actions

Um GitHub-Actions-Laufzeit zu sparen, läuft der macOS-Build (`.github/workflows/macos-build.yml`) **nicht** bei normalen Pushes, sondern ausschließlich:

- manuell in GitHub unter **Actions → Build & Package macOS 10.15 MindmapMac → Run workflow**, oder
- automatisch beim Pushen eines Release-Tags der Mac-App (`macos-v*`, z. B. `macos-v1.2.0`). Das Repo enthält auch die Web-App; Tags `v*` lösen deshalb nichts mehr aus.

Lade nach einem manuellen Lauf das ZIP-Artifact (`MindmapMac-macos10.15-x86_64.zip`) herunter, entpacke es und schiebe `MindmapMac.app` in den Ordner **Programme**. Veröffentlichte Versionen liegen unter *Releases* (`MindmapMac-v<Version>-macos10.15-x86_64.zip`, Tag `macos-v<Version>`).

### Gatekeeper-Freigabe beim ersten Start

Da die App ad-hoc signiert ist (ohne kostenpflichtigen Apple-Notarisierungs-Account), blockiert macOS beim ersten normalen Doppelklick. Du hast zwei Möglichkeiten:

- **Im Finder:** Rechtsklick auf `MindmapMac.app` → **Öffnen** → im Dialog erneut **Öffnen** bestätigen.
- **Im Terminal:**
  ```bash
  xattr -dr com.apple.quarantine /Applications/MindmapMac.app
  ```

### Updates

Die App sucht einmal am Tag bei GitHub nach einer neuen Version ([Sparkle](https://sparkle-project.org) 2.9.6, die letzte Reihe für Catalina). „Installieren“ lädt sie, ersetzt die alte und startet neu. Von Hand geht es über **Mindmap → Nach Updates suchen…**, die Schalter stehen unter **Einstellungen → Updates**.

- Dafür muss die App im Ordner **Programme** liegen.
- Wegen der Ad-hoc-Signatur kann macOS nach einem Update einmal nach dem Schlüsselbund fragen: Mac-Passwort eingeben und **Immer erlauben** wählen.
- Versionen bis 1.1.0 kennen noch keine Updates und müssen einmal von Hand ersetzt werden.
- Solange in `macos/scripts/package_app.sh` noch der Platzhalter für den öffentlichen Schlüssel steht, bleiben Updates in der App aus (Menüpunkt grau, „Hier nicht verfügbar“).

**Einmalig einrichten (auf einem Mac):**

1. `swift macos/scripts/update_key.swift new` erzeugt ein Schlüsselpaar. Zeile 1 ist der **private**, Zeile 2 der **öffentliche** Schlüssel.
2. Den privaten Schlüssel als GitHub-Secret `SPARKLE_PRIVATE_KEY` speichern (*Settings → Secrets and variables → Actions*) und zusätzlich im Passwortmanager sichern. Nie committen. Geht er verloren, müssen alle Nutzer einmal von Hand aktualisieren.
3. Den öffentlichen Schlüssel als `UPDATE_PUBLIC_KEY` in `macos/scripts/package_app.sh` eintragen und committen. Ein späterer Tausch schneidet alle installierten Apps von Updates ab.

**Veröffentlichen:** In `macos/scripts/package_app.sh` Version **und** Build-Nummer erhöhen, die Neuerungen auf Deutsch in `macos/docs/releases/v<Version>.md` schreiben (die App zeigt sie vor dem Update), auf `main` bringen und den Tag `macos-v<Version>` pushen. `macos-build.yml` baut, prüft den öffentlichen Schlüssel gegen das Secret, lässt eine echte App sich auf dem Runner selbst aktualisieren und signiert dann ZIP und `appcast.xml`. Das Release `macos-v<Version>` enthält die ZIP-Datei; die Update-Liste `appcast.xml` liegt zusätzlich im festen Release `macos-updates`, das die App abfragt. So kann die Web-App eigene Releases haben, ohne die Updates der Mac-App zu stören. Tag und Version in `package_app.sh` müssen übereinstimmen, sonst bricht der Lauf ab.

### Lokale Catalina-Kompatibilitätsprüfung

Vor einem CI-Lauf kannst du auf Linux oder macOS lokal prüfen, dass keine inkompatiblen APIs (macOS 11+, SwiftUI, Swift Concurrency, `NSBezierPath.cgPath`) eingeschleppt wurden:

```bash
python3 macos/scripts/check_catalina.py
```

## Lokale Entwicklung & Tests

Voraussetzung: Node.js `>= 20` und npm.

```bash
# Abhängigkeiten installieren
npm install

# Alle Tests ausführen (@mindmap/core, @mindmap/server & @mindmap/web)
npm test

# Pakete bauen
npm run build

# Entwicklungsserver starten (API auf Port 8109)
npm run dev:server

# Web-Frontend im Dev-Modus starten (mit Proxy auf /api -> 127.0.0.1:8109)
npm run dev --workspace=apps/web
```

## Weiterführende Dokumentation

- [FORMAT.md](FORMAT.md) — Vollständige Spezifikation des Dateiformats (`map.json` v1, `map.md`, atomares Schreiben, `.history/`, `.trash/`)
- [DESIGN.md](DESIGN.md) — Designsprache, Farb-Tokens (Hell & Dunkel), Layout- und Bedienkonventionen für Web und macOS
