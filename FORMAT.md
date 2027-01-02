# Datenformat-Spezifikation (`FORMAT.md`)

Dieses Dokument beschreibt das offene, dateibasierte Speicherformat der Mindmap-Anwendung (Formatversion `1`).
Alle Mindmaps werden ohne Datenbank direkt als menschenlesbare Dateien im Dateisystem abgelegt.

---

## 1. Ordnerstruktur

Innerhalb des konfigurierten Datenverzeichnisses (`DATA_DIR`, Standard `./daten`) liegt jede Mindmap in einem eigenen Ordner mit ihrer eindeutigen `<id>`:

```text
<DATA_DIR>/
  <id>/
    map.json           # Kanonische Mindmap-Struktur (Formatversion 1)
    map.md             # Automatisch generierte, ohne App lesbare Markdown-Ansicht
    assets/            # Lokale Anhänge (Bilder, Skizzen) zu Knoten dieser Map
    .history/          # Automatische Versionsstände (ausgedünnt, siehe § 5)
      rev-000001-<timestamp>-<seq>-<rand>.json
  pins.json            # Angepinnte Mindmaps, für alle Geräte gleich
  .trash/              # Papierkorb für gelöschte Mindmaps
    <trashId>/
      map.json
      map.md
      assets/
      .history/
      .trash-meta.json # Metadaten zum Löschzeitpunkt & ursprünglicher ID
```

### Angepinnte Mindmaps (`pins.json`)

```json
{ "formatVersion": 1, "pinned": ["mechanik", "analysis"] }
```

- Anpinnen gehört nicht zum Inhalt einer Map und steht deshalb nicht in `map.json`: `revision`, `updatedAt` und Verlauf bleiben gleich.
- `PUT /api/maps/:id/pin` mit `{ "pinned": true | false }` schreibt die Datei atomar. Gibt es die Map nicht: 404.
- Fehlt die Datei oder ist ihr Inhalt defekt, ist nichts angepinnt; das nächste Anpinnen schreibt sie neu. IDs ohne Map werden ignoriert und beim nächsten Schreiben entfernt.
- Beim Verschieben in den Papierkorb merkt sich `.trash-meta.json` das Anpinnen (`"pinned": true`), Wiederherstellen setzt es wieder.
- `GET /api/maps` liefert je Map zusätzlich `pinned`, `branchColors` (effektive Farben der ersten drei Hauptäste; ein ungefärbter Hauptast erbt dabei `root.color`), `taskDone` und `taskTotal`. Ältere Clients ignorieren diese Felder.

### ID-Regeln & Pfadsicherheit

Alle Map-IDs, Knoten-IDs, Querverbindungs-IDs und Versions-IDs müssen strikt dem regulären Ausdruck

```text
^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$
```

entsprechen. Dadurch sind versteckte Namen (`.trash`, `.history`), Pfadtrenner (`/`, `\`) sowie Path-Traversal-Sequenzen (`..`) ausgeschlossen.

---

## 2. `map.json` (Formatversion 1)

`map.json` ist UTF-8-kodiertes, lesbar eingerücktes JSON. Halbe Zeichen (etwa `\ud83d` ohne zweite Hälfte, der Rest eines zerschnittenen Emoji) ersetzt der Server beim Speichern, Importieren und Laden durch `U+FFFD`, weil Swift sonst die ganze Datei ablehnt. Hat er beim Speichern etwas ersetzt, antwortet er auch bei `Prefer: return=minimal` mit der ganzen Karte.

**Neue Felder brauchen eine Entscheidung.** Server und Web-App behalten Felder, die sie nicht kennen. Die Mac-App liest nur die hier beschriebenen und schreibt beim Speichern auch nur diese, in der ganzen Karte. Kommt ein Feld dazu, entfernt es also jede ältere Mac-App beim ersten Speichern. Vor jedem neuen Feld ist deshalb zu klären, ob dieser Verlust hinnehmbar ist, ob erst alle Mac-Apps aktualisiert werden oder ob es eine neue `formatVersion` braucht.

### Top-Level-Felder (`MindmapDocument`)

| Feld | Typ | Beschreibung |
| --- | --- | --- |
| `formatVersion` | `1` | Feste Formatversion (`FORMAT_VERSION = 1`). |
| `id` | `string` | Eindeutige ID der Mindmap (entspricht dem Ordnernamen). Weicht sie ab, etwa nach dem Kopieren oder Umbenennen eines Ordners, gilt überall der Ordnername; das nächste Speichern gleicht `id` an. |
| `title` | `string` | Anzeigename der Mindmap in der Übersicht. |
| `createdAt` | `string` | Erstellungszeitpunkt als ISO-8601-Zeitstempel (UTC). Kopien und Importe, deren ID der Server wählt, bekommen einen eigenen. Unterscheidet Mindmaps, die nacheinander dieselbe ID hatten (`expectedCreatedAt`). |
| `updatedAt` | `string` | Zeitpunkt der letzten Änderung als ISO-8601-Zeitstempel (UTC). |
| `revision` | `number` | Monoton steigende Ganzzahl (startet bei `1`), vom Server bei jedem Speichern um `1` erhöht. Dient der optimistischen Konflikterkennung (`expectedRevision`). |
| `rootId` | `string` | ID des zentralen Wurzelknotens (muss in `nodes` existieren und `parentId: null` haben). |
| `layout` | `LayoutSettings` | Layout-Einstellungen: `{ direction: "balanced" \| "right", horizontalGap: number, verticalGap: number }`. |
| `nodes` | `Record<string, MindmapNode>` | Alle Knoten der Mindmap als Map von `node.id` auf `MindmapNode`. Muss einen zusammenhängenden, zyklenfreien Baum mit Wurzel `rootId` bilden. |
| `crossLinks` | `CrossLink[]` | Liste optionaler Querverbindungen zwischen zwei beliebigen unterschiedlichen Knoten. |

### Knoten (`MindmapNode`)

| Feld | Typ | Beschreibung |
| --- | --- | --- |
| `id` | `string` | Eindeutige Knoten-ID (muss dem Schlüssel in `nodes` entsprechen). |
| `parentId` | `string \| null` | ID des Elternknotens (`null` ausschließlich beim Wurzelknoten). |
| `childIds` | `string[]` | Geordnete Liste der Kind-IDs (konsistent mit `child.parentId === node.id`, keine Duplikate). |
| `text` | `string` | Knotenbeschriftung (kann Zeilenumbrüche und später auch Formelsyntax enthalten). |
| `color` | `NodeColorId \| null` | Optionale Farbkodierung: `"blue" \| "teal" \| "green" \| "amber" \| "orange" \| "red" \| "purple" \| "slate"` oder `null`. Vererbung (Format `v1`, Web & macOS identisch): Ein Knoten erbt die Farbe seines nächsten gefärbten Vorfahren bis einschließlich des Zentralknotens (`root.color`). Eine Farbe am Zentralknoten färbt also alle Hauptäste und deren Nachkommen ohne eigene Farbe; eine eigene Farbe an einem Ast oder Unterknoten hat für diesen Knoten und seinen Teilbaum Vorrang. Ohne gefärbten Vorfahren gilt Standard-Schiefer (`null`). |
| `collapsed` | `boolean` | Ob der Teilbaum unterhalb dieses Knotens eingeklappt ist. |
| `side` | `"left" \| "right" \| "center"` (optional) | Seite relativ zum Wurzelknoten (`"center"` für Root, `"left"`/`"right"` für Äste). |
| `task` | `{ checked: boolean } \| null` | Aufgabenstatus. `null` bedeutet normaler Knoten; `{ checked: false \| true }` aktiviert die Checkbox. |
| `position` | `{ x: number, y: number }` | **Mittelpunkt** der Knoten-Bounding-Box in Canvas-Koordinaten. Der Wurzelknoten liegt standardmäßig bei `{ x: 0, y: 0 }`. |
| `manualPosition` | `boolean` (optional) | `true`, wenn der Knoten frei auf der Fläche verschoben wurde. Das automatische Layout erhält manuelle Positionen bei, bis sie zurückgesetzt oder per „Automatisch anordnen“ neu ausgerichtet werden. |
| `size` | `{ width: number, height: number }` | Breite und Höhe der Bounding-Box in Canvas-Einheiten (Standard-Heuristik je Text, überschreibbar durch exakt gemessene Größen, z. B. für KaTeX-Formeln oder Anhänge). |
| `attachments` | `NodeAttachment[]` | Vorbereitetes Feld für lokale Bilder und Skizzen im Ordner `assets/`. |
| `paperlessLinks` | `PaperlessLink[]` | Vorbereitetes Feld für Verknüpfungen zu Paperless-ngx-Dokumenten. |
| `note` | `string` (optional) | Längere optionale Notiz zum Knoten. |
| `createdAt` | `string` | Erstellungszeitpunkt (ISO-8601). |
| `updatedAt` | `string` | Änderungszeitpunkt (ISO-8601). |

### Vorbereitete Erweiterungsfelder

#### `NodeAttachment` (Bilder & Skizzen)

```json
{
  "id": "att_01",
  "type": "image",
  "filename": "skizze-01.png",
  "mimeType": "image/png",
  "width": 640,
  "height": 480,
  "alt": "Systemskizze",
  "createdAt": "2026-12-29T00:00:00.000Z"
}
```

- `type`: `"image"` oder `"sketch"`.
- `filename`: Dateiname relativ zum Ordner `<id>/assets/` (ohne Pfadtrenner und ohne `..`).

#### `PaperlessLink` (Paperless-ngx-Referenzen)

```json
{
  "documentId": 128,
  "title": "Jahresabrechnung 2026",
  "correspondent": "Stadtwerke",
  "documentType": "Rechnung"
}
```

- `documentId`: Positive Ganzzahl (ID in Paperless-ngx).
- `title`: Dokumenttitel zum Zeitpunkt der Verknüpfung (bleibt auch offline lesbar).
- `correspondent` / `documentType`: Optionale Metadaten (`string | null`).

#### Formeln (z. B. KaTeX)

Formeln werden direkt im `text`-Feld (z. B. in LaTeX-Notation) gespeichert. Da die gerenderte Formelgröße von der Textheuristik abweichen kann, schreibt der Client die gemessenen Abmessungen in `node.size` (`width`, `height`), sodass das automatische Layout ohne Überlappung neu berechnet wird.

### Querverbindungen (`CrossLink`)

```json
{
  "id": "link_01",
  "fromId": "n_a",
  "toId": "n_b",
  "label": "hängt ab von",
  "color": "amber"
}
```

- `fromId` und `toId` müssen existierende, voneinander verschiedene Knoten-IDs sein.
- Beim Löschen eines Knotens (oder Teilbaums) werden alle Querverbindungen entfernt, deren Endpunkte gelöscht wurden.

### Koordinatenkonvention

- `node.position` bezeichnet immer den **Mittelpunkt** `(x, y)` des Knotens.
- Die Bounding-Box eines Knotens ist dementsprechend:
  `[x - size.width / 2, x + size.width / 2] × [y - size.height / 2, y + size.height / 2]`.
- Der Wurzelknoten liegt stets bei `(0, 0)`.

---

## 3. `map.md` (Automatische Markdown-Ansicht)

Bei jedem Anlegen, Speichern und Wiederherstellen erzeugt der Server parallel zu `map.json` atomar die Datei `map.md`. Sie bleibt vollständig ohne die Mindmap-App lesbar:

- Der Wurzelknoten bildet die Hauptüberschrift (`# <Root-Text>`).
- Kinder und Unteräste werden als mit jeweils **2 Leerzeichen** eingerückte Listenpunkte dargestellt:
  - Normale Knoten: `- Text`
  - Offene Aufgaben: `- [ ] Text`
  - Erledigte Aufgaben: `- [x] Text`
- Optionale Knotennotizen werden eingerückt als Blockzitat (`> Notiz`) unter dem Knoten ausgegeben.
- Existieren Querverbindungen, folgt am Ende ein Abschnitt `## Querverbindungen` mit Einträgen der Form `- Knoten A → Knoten B (Beschriftung)` (ohne Klammern, falls keine Beschriftung gesetzt ist).

---

## 4. Atomares Schreiben & Konfliktschutz

### Atomares Schreiben (`writeFileAtomic`)

Jeder Schreibvorgang auf `map.json`, `map.md`, `pins.json`, `.trash-meta.json` und auf Bilder in `assets/` erfolgt strikt atomar:

1. Eine temporäre Datei im **selben Verzeichnis** anlegen (`<dir>/.<dateiname>.tmp.<pid>.<zufall>`).
2. Vollständigen Inhalt schreiben und mittels `fsync` (`FileHandle.sync()`) auf den Datenträger flushen.
3. Datei schließen und per atomarem `rename()` über die Zieldatei schieben.
4. Den Ordner mit `fsync` sichern, erst danach antwortet der Server. Sonst könnte ein Stromausfall das `rename()` zurücknehmen. Dateisysteme, die das nicht können, werden toleriert.
5. Im Fehlerfall wird die temporäre Datei sofort entfernt; die bisherige Zieldatei bleibt unbeschädigt.
6. Was ein Absturz an temporären Dateien hinterlässt, entfernt der Server nach seinem nächsten Start, auch im Papierkorb und im Verlauf: nur genau dieses Namensmuster und nur, wenn die Datei seit über einer Stunde unverändert ist. Links folgt er nicht.
7. Eine neue Map entsteht samt Bildern in einem versteckten Ordner (`.new-<zufall>`) und bekommt ihren Namen erst zum Schluss, per `rename()`. Ein Absturz hinterlässt also nie eine halbe Map unter ihrer ID. Übrig gebliebene `.new-`-Ordner entfernt der Server wie temporäre Dateien. Ein Ordner ohne `map.json`, in dem höchstens leere `assets/` und `.history/` und temporäre Dateien liegen (so hinterließen ihn ältere Versionen), gilt als frei. Liegt irgendetwas anderes darin, bleibt er unangetastet und die ID belegt.

### Konflikterkennung (`expectedRevision`)

Bei `PUT /api/maps/:id` übermittelt der Client `{ map, expectedRevision }`. Stimmt `expectedRevision` nicht mit der aktuellen `revision` auf dem Server überein, lehnt der Server das Speichern mit **HTTP 409 Conflict** ab und liefert `{ error: "conflict", serverMap, serverRevision, expectedRevision }` zurück. Der gespeicherte Stand auf der Platte wird dabei niemals stillschweigend überschrieben.

Zusätzlich kann der Client `expectedCreatedAt` mitsenden, das `createdAt` des Stands, auf dem seine Änderung beruht. Passt es nicht, antwortet der Server ebenso mit 409, auch bei gleicher Revision: Die Map wurde gelöscht und unter derselben ID neu angelegt. Aus `map.createdAt` schließt er das nicht, denn nach einem Konflikt darf bewusst ein Stand mit anderem `createdAt` gespeichert werden. Ältere Apps senden das Feld nicht, ältere Server übergehen es.

Hat die Map mehr als 1000 Ebenen unter dem Wurzelknoten, lehnen Speichern, Anlegen und Import sie mit **HTTP 400** und `too_deep` ab. Lesen lässt sie sich trotzdem.

Ist die Map zu groß, antwortet der Server mit **HTTP 413**: `body_too_large` ab 16 MB, `too_large_for_memory`, wenn sein Arbeitsspeicher dafür nicht reicht. Gespeichert ist dann nichts, und dieselbe Map noch einmal zu senden hilft nicht.

Mit `Prefer: return=minimal` enthält die Antwort statt der ganzen Map nur, was der Server geändert hat: `{ "saved": { "id", "revision", "updatedAt", "nodeCount" } }`, dazu die Kopfzeile `Preference-Applied`. Fehler und Konflikte bleiben vollständig. Ältere Server antworten trotzdem mit `{ map }`, deshalb entscheiden Apps an der Form der Antwort. Passen `id` oder `nodeCount` nicht, gilt die Map nicht als gespeichert.

### Nachfragen statt neu laden (`ETag`)

`GET /api/maps/:id` und Bilder tragen einen schwachen `ETag`. Er hängt an der Datei (Inode, Größe, `mtime`, `ctime`), ändert sich also bei jedem Speichern und bei jeder Änderung von außen. Mit `If-None-Match` antwortet der Server `304` ohne Inhalt, solange die Datei dieselbe ist. Direkt nach einer Änderung (100 ms) fehlt der `ETag`. Karten tragen `Cache-Control: private, no-cache`: behalten erlaubt, aber vor jeder Nutzung nachfragen.

JSON-Antworten ab 8 kB schickt der Server komprimiert, wenn der Client `br` oder `gzip` anbietet.

---

## 5. Versionsverlauf (`.history/`)

- Vor jedem Überschreiben von `map.json` (sowie vor dem Wiederherstellen eines älteren Standes) wird der bisherige Inhalt von `map.json` im Ordner `<id>/.history/` gesichert, Byte für Byte. Er ist dort dauerhaft gespeichert, bevor `map.json` ersetzt wird.
  Dafür bekommt die alte Datei einen zweiten Namen (Hardlink); wo das nicht geht, wird sie atomar kopiert. Ändert jemand `map.json` während des Speicherns von außen, liest der Server neu und prüft `expectedRevision` noch einmal. Ganz lückenlos ist das nicht: Trifft die Änderung genau zwischen diese letzte Prüfung und das `rename()`, geht sie verloren (gezielt ins Speichern hinein geschrieben rund 4 von 1000 Mal). Wer `map.json` von Hand oder mit Skripten ändert, tut das am besten, wenn gerade niemand in der Map schreibt.
  Bricht der Server zwischen Hardlink und `rename()` ab, sind `map.json` und der neueste Stand vorübergehend dieselbe Datei. Beim nächsten Start trennt er sie wieder.
- Dateinamen folgen dem Schema:
  `rev-<6-stellige-Revision>-<epochMs>-<seq>-<rand>.json`, bei Bedarf mit `-del` vor `.json`
  - `<epochMs>` ist der Zeitpunkt, zu dem dieser Stand gespeichert wurde (`updatedAt`). In älteren Dateien ist es der Zeitpunkt, zu dem er ersetzt wurde.
  - Die Reihenfolge ergibt sich aus diesem Zeitpunkt, erst bei Gleichstand aus Revision und `<seq>`. Nach dem Namen zu sortieren genügt nicht: Die Revision springt zurück, wenn jemand einen alten Stand nach `map.json` kopiert.
  - `-del` heißt: Das nächste Speichern hat mindestens 3 Knoten entfernt.
- Bis zu 20 Stände bleiben immer alle erhalten. Darüber wird nach jedem Speichern **ausgedünnt**, der älteste überzählige Stand zuerst. Es bleiben:
  - die neuesten 10,
  - der Stand am Ende jedes 10-Minuten-Fensters der letzten 2 Stunden, jeder Stunde der letzten 24 Stunden und jedes Tages (UTC) der letzten 30 Tage; das ist der Stand, der zu diesem Zeitpunkt galt, auch wenn er viel älter ist,
  - Stände mit `-del` 30 Tage lang, davon höchstens die neuesten 20.
  Der gerade angelegte Stand bleibt in jedem Fall, ebenso Stände aus der Zukunft, solange die Uhr sie nicht eingeholt hat. Eine zurückgestellte Uhr kostet so keinen Verlauf.
  Das sind selten mehr als 80 Dateien. Dateien mit anderem Namen rührt das Ausdünnen nicht an.
- Über `GET /api/maps/:id/history` lassen sich die gespeicherten Stände abrufen (neueste zuerst; `changesAfter` zählt, was bis zum nächstneueren Stand entfernt, hinzugefügt und geändert wurde) und über `POST /api/maps/:id/history/:versionId/restore` wiederherstellen. Die Wiederherstellung erhöht die `revision` um `1` und aktualisiert `map.md` ebenfalls atomar.

---

## 6. Papierkorb (`.trash/`)

- `DELETE /api/maps/:id` löscht keine Daten sofort, sondern verschiebt den gesamten Map-Ordner (`map.json`, `map.md`, `assets/`, `.history/`) atomar nach `<DATA_DIR>/.trash/<trashId>/`.
- Im verschobenen Ordner wird atomar `.trash-meta.json` mit `id`, `originalId`, `title`, `deletedAt`, `revision` und `nodeCount` abgelegt, bei angepinnten Maps auch `pinned`.
- `GET /api/trash` listet alle Einträge im Papierkorb.
- `GET /api/trash/:id` liefert den Inhalt eines Eintrags (`{ map }`), ohne ihn wiederherzustellen.
- Solange eine Map im Papierkorb liegt, vergibt der Server ihre ID nicht an eine neue. Ein Gerät kann noch ungesendete Änderungen für die gelöschte Map haben, sie würden sonst in der neuen landen.
- `POST /api/trash/:id/restore` verschiebt den Ordner zurück nach `<DATA_DIR>/`. Ist die ursprüngliche ID zwischenzeitlich neu vergeben worden, wird automatisch ein freier Suffix (`-2`, `-3`, …) angehängt, `map.json` entsprechend aktualisiert, `.trash-meta.json` entfernt und `map.md` neu erzeugt.
- Erst `DELETE /api/trash/:id` entfernt den Ordner endgültig vom Dateisystem.

---

## 7. Erweiterungen (Etappen 2–5)

### Formeln (LaTeX-Segmentierung)

- Knotentexte können Inline-Formeln (`$...$`, einzeilig) sowie abgesetzte Formeln (`$$...$$`, auch mehrzeilig) enthalten.
- Maskierte Dollarzeichen (`\$`) bleiben als normales `$` erhalten; unabgeschlossene Delimiter fallen sicher auf normalen Text zurück.
- `@mindmap/core` stellt `parseMathSegments()`, `hasMath()` und den Baustein-Katalog `PHYSICS_FORMULA_SNIPPETS` bereit und berücksichtigt hohe Formeln (`\frac`, `\int`, `\sum`, `$$...$$`) bereits in `estimateNodeSize()`.

### Bilder & SVG-Skizzen (`<id>/assets/`)

- Erlaubte MIME-Typen (max. 15 MiB pro Datei): `image/png`, `image/jpeg`, `image/webp`, `image/gif`, `image/svg+xml`.
- Dateinamen unterliegen der strengen Regel `^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$` (kein `..`, kein `/`).
- Endpunkte:
  - `POST /api/maps/:id/assets` (`multipart/form-data` für Bilder oder JSON `{ type: "sketch", svg, width?, height?, alt?, filename? }` für SVG-Skizzen)
  - `PUT /api/maps/:id/assets/:filename` (atomares Aktualisieren bestehender `.svg`-Skizzen via JSON `{ svg }` oder `image/svg+xml`)
  - `GET /api/maps/:id/assets/:filename` (mit `X-Content-Type-Options: nosniff`; Bilder `Cache-Control: private, max-age=60`, SVGs `no-cache`, dazu ein `ETag`)
  - `DELETE /api/maps/:id/assets/:filename`

### Paperless-ngx Read-Only-Proxy

- Konfiguration über `PAPERLESS_URL` (Standard `https://paperless.pi`) und optionales `PAPERLESS_TOKEN` (wird niemals geloggt oder an den Client ausgeliefert).
- Ausschließlich lesende `GET`-Anfragen mit strikter TLS-Prüfung (`NODE_EXTRA_CA_CERTS`) und kurzem Timeout (4 s).
- Endpunkte: `GET /api/paperless/status` und `GET /api/paperless/search?q=...` (inkl. lokal für 5 Minuten gecachter Auflösung von Korrespondenten und Dokumenttypen sowie graceful degradation im Offline-Fall).

### Import/Export, globaler Suchindex, ZIP-Backup & Versionsvorschau

- **Markdown & Freeplane (`.mm`)**: Verlustarmer Roundtrip über `parseMarkdownToMindmap`, `exportToFreeplaneXml` und `importFromFreeplaneXml` in `@mindmap/core` sowie die Server-Endpunkte `POST /api/import/markdown`, `POST /api/import/freeplane`, `GET /api/maps/:id/export/markdown` und `GET /api/maps/:id/export/freeplane`.
- **Regeln beim Markdown- und Text-Import** (`importMarkdown.ts`): Jedes Wort der Eingabe steht danach in der Map, außer Frontmatter und Trennlinien.
  - Die erste `#`-Überschrift am Anfang wird Zentralknoten. Alle weiteren Überschriften bilden Ebenen, Listen hängen an der letzten Überschrift.
  - Listenzeichen sind `-`, `*`, `+`, `1.`, `1)`, `•` und `–`, Aufgaben `[ ]` und `[x]`.
  - Fließtext und Codeblöcke werden Notiz des Knotens darüber.
  - Ohne Überschrift und Liste wird jede Zeile ein Knoten, die Einrückung ergibt die Ebene.
  - Ein Text, der selbst mit `[ ] ` beginnt, steht im Export als `\[ ] `.
  - Hauptäste bekommen ihre Farben in derselben Reihenfolge wie beim Anlegen von Hand.
  - Querverbindungen, deren Knoten fehlen, bleiben als Text im Ast „Querverbindungen“.
- **Globaler In-Memory-Suchindex** (keine Datenbank): `GET /api/search?q=...` durchsucht Titel, Knotentexte, Notizen, Querverbindungen und Paperless-Verknüpfungen über alle aktiven Mindmaps; `POST /api/search/rebuild` baut den Index jederzeit aus `daten/*/map.json` neu auf.
- **ZIP-Gesamtexport**: `GET /api/export/zip` liefert alle aktiven Mindmaps (`<id>/map.json`, `<id>/map.md`, `<id>/assets/*`) und `pins.json` als `mindmaps-backup.zip`. Das Archiv entsteht beim Senden, deshalb ohne `Content-Length`. Es geht nach den Ordnern, auch Karten mit defekter `map.json` sind enthalten. Kann etwas nicht gelesen werden, bricht die Verbindung ab; ein sauber beendetes Archiv ist immer vollständig.
- **Versionsvorschau**: `GET /api/maps/:id/history/:versionId` liefert den vollständigen historischen `MindmapDocument`-Stand zur Vorschau vor einem `restore`.

