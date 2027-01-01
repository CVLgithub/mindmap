# Messung des Servers

Startet den gebauten Server als eigenen Prozess mit erfundenen Daten und einem freien Port auf `127.0.0.1` und misst über HTTP. Echte Daten, ein laufender Server oder Paperless werden nie benutzt.

```bash
npm run build                                       # im Stand, der gemessen wird
npm run bench -w @mindmap/server -- run .           # alles einmal, rund 5 Minuten
npm run bench -w @mindmap/server -- compare ../alt . --only schreiben
npm run bench -w @mindmap/server -- io .            # fsync je Speichern, und ob jeder neue Name gesichert ist
npm run bench -w @mindmap/server --                 # zeigt alle Befehle und Optionen
```

`<Build>` ist immer ein Checkout mit eigenem `node_modules`, in dem `npm run build` gelaufen ist. Für den alten Stand:

```bash
mkdir ../alt && git archive <commit> | tar -x -C ../alt && (cd ../alt && npm ci && npm run build)
```

## Regeln, damit die Werte stimmen

- Der Datenordner (`--work`) muss auf einer echten Platte liegen. Auf tmpfs kostet `fsync` nichts, das Skript bricht dort ab.
- Im Betrieb läuft Node 22. Mit `--node <Datei>` bekommt der Server dieselbe Version, auch wenn sonst eine neuere installiert ist.
- Server und Lastgenerator teilen sich zwei zufällig gewählte Kerne mit niedriger Priorität. Nebenher nichts Schweres laufen lassen.
- Jede Gruppe bekommt einen frischen Server. Gruppen, die etwas ändern, bekommen dazu eine frische Kopie der Daten.
- Der Plattencache ist beim Start warm. Ein Start direkt nach dem Hochfahren des Rechners dauert länger.

## Bestände

| Name | Karten | Inhalt |
| --- | ---: | --- |
| klein | 10 | je 40–60 Knoten |
| mittel | 100 | bis 1.000 Knoten |
| gross | 500 | zwei mit 5.000 Knoten, rund 50 MB Bilder, voller Verlauf bei je einer Karte mit 100, 1.000 und 5.000 Knoten |

Notizen, Aufgaben, Links, Querverbindungen, Formeln, Umlaute und Emoji sind gemischt. Die Zufallsfolge ist fest, nur die Zeitangaben richten sich nach der Uhr.

## Was die Spalten bedeuten

- **p50 / p95 / max**: vom Absenden bis zum letzten Byte. Bei weniger als 20 Wiederholungen ist p95 dasselbe wie max.
- **CPU**: Rechenzeit aller Threads des Servers je Anfrage, mal Takt. Ein heißes Notebook taktet auf die Hälfte herunter, dann dauert alles doppelt so lang. Die Takte zeigen trotzdem, was die Arbeit kostet.
  Wo der Server vor allem auf die Platte wartet (`anlegen/leer`), ist der Wert ungenauer.
- **Takt**: Mittel während der Messung. Zeiten zweier Läufe sind nur bei ähnlichem Takt vergleichbar.
- **Antwort**: Bytes auf der Leitung, also komprimiert, wenn der Server das tut.
- **RSS / Spitze**: Speicher nach der Messung und der höchste Wert während der Messung. Er enthält, was frühere Messungen derselben Gruppe hinterlassen haben.
- **start/…/bis-suche**: vom Start bis zur ersten Antwort der Suche, der Speicher ist der danach. `start/…` selbst endet mit der ersten Antwort von `/api/health`.
- **…/unveraendert**: fragt mit `If-None-Match` nach, wie ein Browser, der die Antwort noch hat.
- **speichern/…/kurz**: mit `Prefer: return=minimal`, wie die Web-App. Ein alter Server schickt trotzdem die ganze Karte.
- **laengste-blockade**: die längste Wartezeit auf `/api/health`, während die Sicherung oder die Versionsliste entsteht.
- **verlauf/erstes-oeffnen/…**: Der Server kennt die Versionen noch nicht, ein Wert je Serverstart. `verlauf/liste/…` ist jedes weitere Öffnen, `verlauf/nach-speichern/…` das Öffnen direkt nach einem Speichern (nur die Liste zählt, bei der CPU auch das Speichern).
- **gemischt/…**: Eine Person speichert alle 500 ms eine Karte mit 5.000 Knoten, daneben lesen und suchen andere.

## Wann ein Unterschied belegt ist

`compare` wechselt nach jeder Gruppe zwischen altem und neuem Stand, in jeder zweiten Runde ist der neue zuerst dran (A B, B A …), und vergleicht je Runde das Paar. „Besser“ oder „schlechter“ steht nur da, wenn alles zutrifft, sonst „nicht belegt“:

1. mindestens 6 Runden,
2. die Mediane unterscheiden sich um mindestens 5 % und um mehr als eine kleine feste Schwelle (0,1 ms, 0,3 Mio. Takte, 3 MB, 1 kB geschrieben, 1 Byte),
3. der Vorzeichentest über die Runden liegt unter 5 %: 6 von 6, 7 von 7, 8 von 8, 8 von 9 …

Kleine Unterschiede brauchen mehr Runden, zum Beispiel `--rounds 10`. „Nicht belegt“ heißt nicht „gleich“, sondern nur, dass die Streuung größer war.

Bei vielen Messungen auf einmal trifft das gelegentlich auch durch Zufall zu. Ein einzelner knapper Unterschied, den niemand erwartet hat, gehört deshalb noch einmal gemessen.
