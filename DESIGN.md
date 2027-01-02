# Mindmap – Design-Spezifikation

Stand: 29.12.2026 · Gilt für Web (iPhone ab 375 px, Laptop ab 1280 px) und die native macOS-App (ab 10.15 Catalina, AppKit).

Referenzen, aus denen diese Datei abgeleitet ist:

- `paperless-redesign/paperless-ngx/src-ui/src/redesign-theme.scss` (`--rd-*`-Tokens, Hell und Dunkel)
- `paperless-redesign/mobile/src/theme/tokens.ts` (Typografie, Abstände, Bewegung für Touch)
- `paperless-mac/docs/GLASS-DESIGN.md` (Glas unter AppKit, Tönungen, Schatten, `letOverflow()`)

Alle Kontrastwerte in dieser Datei sind nach WCAG 2.x (relative Luminanz) berechnet. „px“ im Web entspricht 1:1 „pt“ in AppKit.

---

## 1. Designsprache und Prinzipien

**Ziel:** Ein ruhiger Lernplatz. Der Inhalt (Knoten, Formeln, Äste) ist das Einzige, was Farbe tragen darf. Alles andere tritt zurück.

1. **Glas nur für Schwebendes, das man bedient.** Topbar, Aktionsleiste, Editor-Leiste, Seitenleiste (Desktop), Kontextleiste, Sheets. Menüs sind deckend. Knoten, Listen, Karten, Papierkorb-Zeilen und Dialoginhalte sind deckend.
2. **Kein Glas auf Glas.** Knöpfe auf einer Glasfläche bekommen eine Tönung (`--mm-glass-btn-*`), nie ein eigenes Material. Ein Menü, das aus einer Glasleiste aufgeht, ist eine eigene Fläche *neben* der Leiste, nicht in ihr.
3. **Keine Verläufe, kein Schmuck.** Keine bunten Verläufe, keine Glanz-Texturen, keine Illustrationen, keine Emojis in der Oberfläche. Einzige erlaubte Verläufe: der Auslauf des Inhalts unter der Topbar (Abschnitt 4.7) und Schatten.
4. **Keine Apple-Marken-Assets.** Keine SF Symbols, keine Apple-Icons, kein SF-Pro-Webfont. Icons: eigene Strich-Icons (24er-Raster, 1,5 px Strich, runde Enden). Im Web dürfen lokal mitgelieferte Lucide-SVGs (ISC-Lizenz) als Vorlage dienen. Schrift: `system-ui` und lokal mitgeliefertes Inter Variable.
5. **Innere Radien teilen den Mittelpunkt mit den äußeren:** innen = außen − Abstand.
6. **Der neue Zustand gilt sofort.** Animationen zeigen nur den Weg. Jede Animation ist unterbrechbar; „Bewegung reduzieren“ schaltet Wege und Blenden ab.
7. **Sprache:** Deutsch, Du-Form, kurze Beschriftungen (ein bis zwei Wörter), Verben im Infinitiv für Aktionen („Löschen“, „Wiederherstellen“), keine Ausrufezeichen. Zahlen deutsch formatiert („100 %“, „29.12.2026“).
8. **Kontrast:** Jeder Text ≥ 4,5:1 auf seinem tatsächlichen Grund, in Hell und Dunkel. Äste, Rahmen von Bedienelementen und Fokusringe ≥ 3:1 gegen den Canvas. Dekorative Haarlinien sind ausgenommen.
9. **Daumen zuerst:** Auf dem iPhone liegt alles Häufige im unteren Drittel. Jede Trefferfläche ist mindestens 44 × 44 px, auch wenn das sichtbare Element kleiner ist.

### 1.1 Begriffe

Kurze Form auf Knöpfen, lange Form in Menüs, Tooltips und Namen für VoiceOver. Gilt für Web und macOS.

| Sache | Kurz / lang |
|---|---|
| Kind | „Kind“ / „Kind anlegen“ |
| Alle Knoten darunter | „Unterknoten“, nur zum Zählen: „4 Unterknoten gelöscht“ |
| Geschwister | „Daneben“ / „Daneben anlegen“; in der Hilfe „Daneben anlegen, darunter“ und „…, darüber“ |
| Hauptast | „+ Ast“ / „Hauptast anlegen“ |
| Verbindung | „Verbindung“ / „Querverbindung anlegen“ |
| Kästchen | „Checkbox hinzufügen“ / „Checkbox entfernen“ |
| Haken | „Erledigt“ / „Als erledigt markieren“, „Als offen markieren“ |
| Einklappen | „Einklappen“ / „Ausklappen“ |
| Verlauf | Befehl „Verlauf…“, Eintrag „Stand von 14:32“ |
| Fassungen | „Dieses Gerät“ / „Andere Fassung“; „Diese behalten“, „Andere übernehmen“ |
| Rechte Leiste | „Details“ |
| Suche über alles | „In allen Mindmaps suchen“ |
| Bild | „Bild hinzufügen“, Toast „Bild hinzugefügt“ |
| Skizze | „Skizze zeichnen“, Toast „Skizze gespeichert“ |
| Wegnehmen | „Löschen“ für Knoten und Bilder, „Entfernen“ für Verknüpfungen und Verbindungen |
| Sicherung | „Sicherung aller Mindmaps“ |
| Oben festhalten | „Anpinnen“ / „Nicht mehr anpinnen“; Abschnitt „Angepinnt“ |
| Sammelname | „Mindmap“ |

---

## 2. Zentrale CSS-Tokens

Die `--rd-*`-Palette wird als `--mm-*` übernommen und für eine Zeichenfläche verfeinert: Der Canvas ist etwas dunkler als die Knoten, damit deckende weiße Knoten ohne harte Rahmen hervortreten. Akzent- und Statusfarben sind so nachgeschärft, dass sie auch als Text auf dem Canvas ≥ 4,5:1 halten (das Original `#0671e3` erreicht auf `#f3f3f6` nur 4,3:1).

### 2.1 Variablen-Block (verbindlich, als `src/styles/tokens.css`)

```css
@font-face {
  font-family: 'Inter';
  font-style: normal;
  font-weight: 100 900;
  font-display: swap;
  src: url('/fonts/InterVariable.woff2') format('woff2');
}
@font-face {
  font-family: 'Inter';
  font-style: italic;
  font-weight: 100 900;
  font-display: swap;
  src: url('/fonts/InterVariable-Italic.woff2') format('woff2');
}

:root {
  color-scheme: light dark;

  /* ---------- Typografie ---------- */
  --mm-font-sans: system-ui, 'Inter', 'Segoe UI', Roboto, 'Helvetica Neue', Arial, sans-serif;
  --mm-font-node: 'Inter', system-ui, sans-serif; /* Knoten: überall gleiche Metrik → gleiches Layout */
  --mm-font-mono: ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace;
  --mm-font-features: 'cv11' 1, 'ss03' 1;          /* Inter: einstöckiges a aus, runde Zahlen */
  --mm-num: tabular-nums;

  --mm-text-large-title: 28px; /* 34 px Zeilenhöhe, 700 */
  --mm-text-title: 22px;       /* 28, 700 */
  --mm-text-headline: 17px;    /* 22, 600 */
  --mm-text-body: 15px;        /* 20, 400 */
  --mm-text-callout: 13px;     /* 18, 400 – Desktop-UI-Standard */
  --mm-text-meta: 12px;        /* 16, 500 */
  --mm-text-micro: 11px;       /* 13, 600 – Pills, Badges */

  /* ---------- Abstände ---------- */
  --mm-space-1: 4px;
  --mm-space-2: 8px;
  --mm-space-3: 12px;
  --mm-space-4: 16px;
  --mm-space-5: 20px;
  --mm-space-6: 24px;
  --mm-space-8: 32px;
  --mm-hit: 44px;

  /* ---------- Radien ---------- */
  --mm-radius-xs: 6px;
  --mm-radius-sm: 10px;
  --mm-radius-md: 14px;
  --mm-radius-lg: 18px;
  --mm-radius-xl: 22px;
  --mm-radius-sheet: 28px;
  --mm-radius-pill: 9999px;

  /* ---------- Layout ---------- */
  --mm-sidebar-width: 240px;
  --mm-inspector-width: 320px;
  --mm-shell-gap: 12px;          /* Abstand schwebender Flächen zum Fensterrand */
  --mm-topbar-height: 40px;      /* Desktop-Kapseln */
  --mm-topbar-height-touch: 44px;
  --mm-actionbar-height: 60px;   /* iPhone, Icon + Beschriftung */
  --mm-editorbar-height: 48px;
  --mm-ctxbar-height: 36px;      /* Desktop-Kontextleiste, unten angedockt */

  /* ---------- Glas-Material (Web) ---------- */
  --mm-blur-bar: blur(20px) saturate(170%);
  --mm-blur-panel: blur(28px) saturate(180%);
  --mm-blur-sheet: blur(32px) saturate(180%);

  /* ---------- Bewegung ---------- */
  --mm-ease-out: cubic-bezier(0.22, 1, 0.36, 1);
  --mm-ease-spring: cubic-bezier(0.34, 1.36, 0.64, 1); /* leichtes Nachfedern, nur für Erscheinen */
  --mm-dur-fast: 180ms;
  --mm-dur-normal: 260ms;
  --mm-dur-slow: 360ms;
  --mm-press-scale: 0.96;

  /* ================= HELL ================= */
  /* Canvas */
  --mm-canvas: #f3f3f6;
  --mm-canvas-dot: rgba(17, 17, 20, 0.10);       /* ≈ #dcdcdf, 1,2 px Punkt, 24 px Raster */
  --mm-canvas-dot-major: rgba(17, 17, 20, 0.16); /* jeder 5. Punkt (120 px) – nur ab Zoom ≥ 0,75 */
  --mm-chrome-bg: #f2f2f5;                        /* Startbildschirm, Listen, Papierkorb */

  /* Deckende Flächen */
  --mm-surface: #ffffff;
  --mm-surface-hover: #f6f6f9;
  --mm-surface-subtle: #ebebf0;
  --mm-pill: #ececf0;
  --mm-pill-hover: #e2e2e8;
  --mm-segmented: #e9e9ee;
  --mm-segmented-active: #ffffff;

  /* Knotenflächen */
  --mm-node-root-bg: #1c1c1e;           /* Zentralknoten: dunkle Insel, Text 17:1 */
  --mm-node-root-text: #ffffff;
  --mm-node-branch-bg: var(--mm-branch-fill);    /* Hauptast: Tint der Astfarbe, s. Abschnitt 3 */
  --mm-node-branch-border: var(--mm-branch-border);
  --mm-node-branch-text: var(--mm-branch-text);
  --mm-node-bg: #ffffff;                 /* Unterknoten */
  --mm-node-border: rgba(17, 17, 20, 0.10);
  --mm-node-text: #1c1c1e;               /* 17,0:1 auf Weiß */
  --mm-node-text-done: #6e6e76;          /* erledigt, 5,1:1 auf Weiß */
  --mm-node-selected-ring: #0a6ad6;      /* 2 px Ring mit 2 px Abstand */
  --mm-node-selected-bg: #f1f6fd;        /* nur Unterknoten; Hauptäste behalten ihren Tint */
  --mm-node-drop-bg: rgba(10, 106, 214, 0.10);
  --mm-node-drop-border: #0a6ad6;        /* 2 px gestrichelt 5/4 */
  --mm-node-drop-insert: #0a6ad6;        /* 3 px Einfügelinie beim Umsortieren */
  --mm-node-ghost-opacity: 0.55;         /* gezogener Knoten */

  /* Linien */
  --mm-link: #6e6e76;                    /* Querverbindung, 4,6:1 auf Canvas */
  --mm-link-label-bg: #ffffff;
  --mm-link-label-text: #4f4f56;

  /* Rahmen */
  --mm-border-subtle: rgba(17, 17, 20, 0.08);
  --mm-border-medium: rgba(17, 17, 20, 0.14);
  --mm-border-strong: rgba(17, 17, 20, 0.22);
  --mm-border-control: #8a8a92;           /* Checkbox, Eingabefelder: 3,2:1 */

  /* Text */
  --mm-text: #1c1c1e;                    /* 15,6:1 auf Canvas */
  --mm-text-secondary: #62626a;          /* 5,6:1 auf Canvas */
  --mm-text-tertiary: #6e6e76;           /* 4,6:1 – nur Meta, nie unter 12 px */
  --mm-text-on-accent: #ffffff;
  --mm-text-on-glass: #1c1c1e;           /* 11,3:1 auch über dunklem Inhalt */
  --mm-text-on-glass-secondary: #4f4f56; /* 5,4:1 auch über dunklem Inhalt */

  /* Akzent & Status */
  --mm-accent: #0a6ad6;                  /* Füllung: Weiß darauf 5,2:1 */
  --mm-accent-hover: #0a5fc0;
  --mm-accent-text: #0a63c9;             /* Links/Text auf Canvas 5,3:1 */
  --mm-accent-soft: rgba(10, 106, 214, 0.12);
  --mm-accent-ring: rgba(10, 106, 214, 0.32);
  --mm-success: #16803f;                 /* Weiß darauf 5,0:1 */
  --mm-success-soft: rgba(22, 128, 63, 0.12);
  --mm-success-text: #15703a;
  /* „1/1“ am Zentralknoten, hell und dunkel gleich */
  --mm-pill-done-root-bg: #e3f0e8;
  --mm-pill-done-root-text: #15703a;
  --mm-warn: #b45309;                    /* 5,0:1 auf Weiß */
  --mm-warn-soft: rgba(245, 158, 11, 0.16);
  --mm-danger: #c4302b;                  /* 5,5:1 auf Weiß, Weiß darauf 5,5:1 */
  --mm-danger-soft: rgba(196, 48, 43, 0.10);
  --mm-danger-border: rgba(196, 48, 43, 0.24);

  /* Glas (Tönung über Weichzeichner) */
  --mm-glass-bar: rgba(250, 250, 253, 0.84);
  --mm-glass-panel: rgba(244, 244, 248, 0.86);
  --mm-glass-sheet: rgba(250, 250, 252, 0.90);
  --mm-glass-solid: #f4f4f7;             /* Fallback ohne backdrop-filter / reduzierte Transparenz */
  --mm-glass-solid-border: rgba(17, 17, 20, 0.14);
  --mm-glass-edge: rgba(255, 255, 255, 0.85);   /* Lichtkante oben, 1 px innen */
  --mm-glass-hairline: rgba(0, 0, 0, 0.12);     /* 0,5 px außen */
  --mm-glass-btn: rgba(17, 17, 20, 0.05);       /* Knopf-Tönung auf Glas */
  --mm-glass-btn-hover: rgba(17, 17, 20, 0.09);
  --mm-glass-btn-active: rgba(17, 17, 20, 0.14);
  --mm-glass-divider: rgba(17, 17, 20, 0.12);
  --mm-scrim: rgba(20, 22, 28, 0.24);

  /* Schatten */
  --mm-shadow-node: 0 1px 2px rgba(0, 0, 0, 0.05), 0 2px 8px rgba(0, 0, 0, 0.04);
  --mm-shadow-node-hover: 0 2px 6px rgba(0, 0, 0, 0.07), 0 8px 20px rgba(0, 0, 0, 0.06);
  --mm-shadow-node-drag: 0 10px 28px rgba(0, 0, 0, 0.16), 0 2px 8px rgba(0, 0, 0, 0.08);
  --mm-shadow-bar: 0 0.5px 1.5px rgba(0, 0, 0, 0.10), 0 8px 18px rgba(0, 0, 0, 0.10);
  --mm-shadow-panel: 0 0.5px 1.5px rgba(0, 0, 0, 0.08), 0 7px 18px rgba(0, 0, 0, 0.08);
  --mm-shadow-sheet: 0 24px 64px rgba(0, 0, 0, 0.18), 0 4px 16px rgba(0, 0, 0, 0.08);

  /* Tooltip */
  --mm-tooltip-bg: #1c1c1e;
  --mm-tooltip-text: #ffffff;
}

/* ================= DUNKEL =================
   Den folgenden Block zweimal einsetzen (Build-Schritt oder Sass-Mixin):
   1) :root[data-theme='dark'] { … }
   2) @media (prefers-color-scheme: dark) { :root:not([data-theme='light']) { … } }
*/
```

Der Dunkel-Block:

```css
  --mm-canvas: #131315;
  --mm-canvas-dot: rgba(255, 255, 255, 0.08);      /* ≈ #262628 */
  --mm-canvas-dot-major: rgba(255, 255, 255, 0.13);
  --mm-chrome-bg: #151517;

  --mm-surface: #242429;
  --mm-surface-hover: #2d2d33;
  --mm-surface-subtle: #313137;
  --mm-pill: #2a2a2f;
  --mm-pill-hover: #35353c;
  --mm-segmented: #28282d;
  --mm-segmented-active: #3a3a41;

  --mm-node-root-bg: #ececf0;           /* Zentralknoten hell auf dunkel, Text 15,5:1 */
  --mm-node-root-text: #151517;
  --mm-node-bg: #242429;
  --mm-node-border: rgba(255, 255, 255, 0.10);
  --mm-node-text: #f5f5f7;               /* 14,3:1 auf #242429 */
  --mm-node-text-done: #9a9aa2;          /* 5,5:1 */
  --mm-node-selected-ring: #4c9bff;      /* 6,5:1 auf Canvas */
  --mm-node-selected-bg: #262f3d;
  --mm-node-drop-bg: rgba(76, 155, 255, 0.16);
  --mm-node-drop-border: #4c9bff;
  --mm-node-drop-insert: #4c9bff;

  --mm-link: #8e8e96;                    /* 5,6:1 auf Canvas */
  --mm-link-label-bg: #242429;
  --mm-link-label-text: #b4b4bb;

  --mm-border-subtle: rgba(255, 255, 255, 0.08);
  --mm-border-medium: rgba(255, 255, 255, 0.14);
  --mm-border-strong: rgba(255, 255, 255, 0.22);
  --mm-border-control: #75757d;

  --mm-text: #f5f5f7;                    /* 16,9:1 auf Canvas */
  --mm-text-secondary: #a8a8b0;          /* 7,7:1 auf Canvas, 6,4:1 auf Fläche */
  --mm-text-tertiary: #8e8e96;           /* 5,6:1 / 4,6:1 */
  --mm-text-on-accent: #ffffff;
  --mm-text-on-glass: #f5f5f7;           /* 9,2:1 auch über hellem Inhalt */
  --mm-text-on-glass-secondary: #bdbdc4; /* 5,4:1 auch über hellem Inhalt */

  --mm-accent: #0a6ad6;                  /* Füllung bleibt, Weiß darauf 5,2:1 */
  --mm-accent-hover: #1a78e6;
  --mm-accent-text: #4c9bff;             /* 6,5:1 auf Canvas */
  --mm-accent-soft: rgba(76, 155, 255, 0.20);
  --mm-accent-ring: rgba(76, 155, 255, 0.45);
  --mm-success: #4cc27a;                 /* Haken darauf #151517: 8,1:1 */
  --mm-success-soft: rgba(76, 194, 122, 0.16);
  --mm-success-text: #4ade80;
  --mm-warn: #fbbf24;
  --mm-warn-soft: rgba(251, 191, 36, 0.16);
  --mm-danger: #ff6b70;                  /* 6,6:1 auf Canvas */
  --mm-danger-soft: rgba(255, 107, 112, 0.14);
  --mm-danger-border: rgba(255, 107, 112, 0.30);

  --mm-glass-bar: rgba(30, 30, 34, 0.84);
  --mm-glass-panel: rgba(27, 27, 31, 0.86);
  --mm-glass-sheet: rgba(32, 32, 36, 0.90);
  --mm-glass-solid: #222226;
  --mm-glass-solid-border: rgba(255, 255, 255, 0.14);
  --mm-glass-edge: rgba(255, 255, 255, 0.14);
  --mm-glass-hairline: rgba(0, 0, 0, 0.55);
  --mm-glass-btn: rgba(255, 255, 255, 0.06);
  --mm-glass-btn-hover: rgba(255, 255, 255, 0.10);
  --mm-glass-btn-active: rgba(255, 255, 255, 0.16);
  --mm-glass-divider: rgba(255, 255, 255, 0.12);
  --mm-scrim: rgba(0, 0, 0, 0.56);

  --mm-shadow-node: 0 1px 3px rgba(0, 0, 0, 0.35), 0 2px 10px rgba(0, 0, 0, 0.25);
  --mm-shadow-node-hover: 0 3px 10px rgba(0, 0, 0, 0.45), 0 10px 24px rgba(0, 0, 0, 0.35);
  --mm-shadow-node-drag: 0 12px 34px rgba(0, 0, 0, 0.6), 0 2px 10px rgba(0, 0, 0, 0.4);
  --mm-shadow-bar: 0 0.5px 1.5px rgba(0, 0, 0, 0.36), 0 8px 18px rgba(0, 0, 0, 0.52);
  --mm-shadow-panel: 0 0.5px 1.5px rgba(0, 0, 0, 0.30), 0 7px 18px rgba(0, 0, 0, 0.38);
  --mm-shadow-sheet: 0 24px 72px rgba(0, 0, 0, 0.65), 0 6px 20px rgba(0, 0, 0, 0.45);

  --mm-tooltip-bg: #2c2c32;
  --mm-tooltip-text: #f5f5f7;
```

Theme-Schalter: `data-theme` auf `<html>` mit `system | light | dark` (Wert `system` = Attribut entfernen). Wahl in `localStorage` (`mm.theme`), in `try/catch`. Vor dem ersten Paint per Inline-Script setzen, damit nichts aufblitzt. `<meta name="theme-color">` je Modus: `#f3f3f6` / `#131315`.

### 2.2 Glasklasse mit Safari-15-Fallback

```css
.mm-glass {
  /* Reihenfolge wichtig: -webkit- zuerst (Safari 15/16), dann Standard */
  -webkit-backdrop-filter: var(--mm-blur-bar);
  backdrop-filter: var(--mm-blur-bar);
  background: var(--mm-glass-bar);
  border: 0.5px solid var(--mm-glass-hairline);
  box-shadow:
    inset 0 1px 0 var(--mm-glass-edge),   /* Lichtkante */
    var(--mm-shadow-bar);
  color: var(--mm-text-on-glass);
  isolation: isolate;                      /* Safari: verhindert Blur-Artefakte an runden Ecken */
}
.mm-glass--panel { -webkit-backdrop-filter: var(--mm-blur-panel); backdrop-filter: var(--mm-blur-panel);
                   background: var(--mm-glass-panel); box-shadow: inset 0 1px 0 var(--mm-glass-edge), var(--mm-shadow-panel); }
.mm-glass--sheet { -webkit-backdrop-filter: var(--mm-blur-sheet); backdrop-filter: var(--mm-blur-sheet);
                   background: var(--mm-glass-sheet); box-shadow: inset 0 1px 0 var(--mm-glass-edge), var(--mm-shadow-sheet); }

@supports not ((-webkit-backdrop-filter: blur(1px)) or (backdrop-filter: blur(1px))) {
  .mm-glass, .mm-glass--panel, .mm-glass--sheet { background: var(--mm-glass-solid); border-color: var(--mm-glass-solid-border); }
}
@media (prefers-reduced-transparency: reduce) {
  .mm-glass, .mm-glass--panel, .mm-glass--sheet {
    -webkit-backdrop-filter: none; backdrop-filter: none;
    background: var(--mm-glass-solid); border-color: var(--mm-glass-solid-border);
  }
}
@media (prefers-contrast: more) {
  :root, [data-theme="dark"], [data-theme="light"] {
    --mm-node-border: var(--mm-border-control);
    --mm-text-secondary: var(--mm-text);
    --mm-text-tertiary: var(--mm-text);
    --mm-text-on-glass-secondary: var(--mm-text-on-glass);
    --mm-node-text-done: var(--mm-text);
    --mm-edge-done-opacity: 1;
  }
  .mm-glass, .mm-glass--panel, .mm-glass--sheet {
    -webkit-backdrop-filter: none; backdrop-filter: none;
    background: var(--mm-glass-solid); border: 1px solid var(--mm-border-strong);
  }
  /* Hauptäste erhalten --mm-branch-line als Rahmen, Auswahlring 3 px.
     Bei forced-colors: active erhalten aktive Knoten und Listenzeilen einen 3 px / 2 px Highlight-Outline. */
}
```

Regeln für Glas im Web:

- **Höchstens 5 Glasflächen gleichzeitig** im DOM sichtbar (Leistung auf dem iPhone, gleiche Grenze wie macOS).
- Auf Glas nur `--mm-text-on-glass` und `--mm-text-on-glass-secondary`. Farbiger Text auf Glas ist verboten (Akzent/Rot/Grün fallen über dunklem Inhalt unter 4,5:1). Status erscheint als Punkt + neutraler Text. Akzent auf Glas nur als gefüllter Knopf (Weiß auf `--mm-accent`).
- Kontrastannahme: Tönung 84 % über beliebigem Inhalt bis Schwarz (Hell) bzw. Weiß (Dunkel). Die Werte oben halten das ein.

---

## 3. Knoten-Farbpalette (8 Astfarben)

Gedämpft, unterscheidbar, keine Signalfarben. Namen sind die UI-Beschriftung im Farbwähler. Vorschlag für Fächer (nur als Platzhalter-Hinweis, nicht in der UI erzwungen): Blau = Mechanik, Petrol = Elektrodynamik, Grün = Mathe, Ocker = Thermodynamik, Kupfer = Experimentalphysik, Ziegel = Prüfungen, Violett = Quanten/Theorie, Schiefer = Organisatorisches.

Jede Farbe hat vier Rollen:

- **Text/Dot** – Beschriftung des Hauptasts und Farbpunkt (≥ 4,5:1 auf dem Tint und auf Weiß bzw. Fläche).
- **Fill** – deckender Tint des Hauptast-Knotens.
- **Border** – 1,5 px Rahmen des Hauptasts.
- **Line** – Farbe der Äste dieses Teilbaums (≥ 3:1 auf dem Canvas).

### 3.1 Hell

| # | Name | Text/Dot | Fill | Border | Line | Text/Fill | Line/Canvas |
|---|---|---|---|---|---|---|---|
| 1 | Blau | `#2c5fb3` | `#ecf1f8` | `#afc2e2` | `#5a82c4` | 5,5:1 | 3,6:1 |
| 2 | Petrol | `#1a6a74` | `#eaf2f2` | `#a8c6ca` | `#4c8b93` | 5,5:1 | 3,6:1 |
| 3 | Grün | `#276b43` | `#ecf2ee` | `#adc7b8` | `#578c6c` | 5,7:1 | 3,6:1 |
| 4 | Ocker | `#6b5d17` | `#f2f0ea` | `#c7c1a7` | `#8c814a` | 5,8:1 | 3,6:1 |
| 5 | Kupfer | `#9a4a19` | `#f6efea` | `#d9baa8` | `#b0724c` | 5,5:1 | 3,6:1 |
| 6 | Ziegel | `#ad3338` | `#f8eded` | `#e0b1b3` | `#bf6064` | 5,5:1 | 3,8:1 |
| 7 | Violett | `#6547b0` | `#f1eef8` | `#c4b9e1` | `#876fc1` | 6,0:1 | 3,8:1 |
| 8 | Schiefer | `#525d6b` | `#eff0f2` | `#bdc1c7` | `#78818c` | 5,9:1 | 3,6:1 |

### 3.2 Dunkel

| # | Name | Text/Dot | Fill | Border | Line | Text/Fill | Line/Canvas |
|---|---|---|---|---|---|---|---|
| 1 | Blau | `#86adf0` | `#333947` | `#4e5f7e` | `#6f8fc5` | 5,1:1 | 5,6:1 |
| 2 | Petrol | `#6cc0c9` | `#303c41` | `#43676d` | `#5b9ea5` | 5,4:1 | 6,0:1 |
| 3 | Grün | `#7cc79a` | `#323d3b` | `#4a6a5a` | `#67a380` | 5,6:1 | 6,2:1 |
| 4 | Ocker | `#cdb862` | `#3d3a33` | `#6c6342` | `#a89753` | 5,7:1 | 6,3:1 |
| 5 | Kupfer | `#eb9a64` | `#423633` | `#795743` | `#c07f55` | 5,2:1 | 5,6:1 |
| 6 | Ziegel | `#f08f91` | `#423539` | `#7b5256` | `#c47779` | 5,0:1 | 5,4:1 |
| 7 | Violett | `#b39ef0` | `#3a3747` | `#61587e` | `#9383c5` | 5,0:1 | 5,5:1 |
| 8 | Schiefer | `#a3adba` | `#38393f` | `#5a5f67` | `#878f99` | 5,1:1 | 5,6:1 |

Herleitung (für spätere Farben gleich anwenden): Hell Fill = 9 % Farbe über Weiß, Border = 38 %, Line = 78 %. Dunkel Fill = 14 % über `#26262b`, Border = 42 %, Line = 80 % über `#131315`. Unterknoten-Text (`--mm-node-text`) auf jedem Fill: ≥ 14,8:1 hell, ≥ 10,3:1 dunkel.

### 3.3 Verwendung

```css
/* Eine Klasse je Farbe setzt vier lokale Variablen; Hell gezeigt, Dunkel analog im Dunkel-Block */
.mm-c1 { --mm-branch-text:#2c5fb3; --mm-branch-fill:#ecf1f8; --mm-branch-border:#afc2e2; --mm-branch-line:#5a82c4; }
.mm-c2 { --mm-branch-text:#1a6a74; --mm-branch-fill:#eaf2f2; --mm-branch-border:#a8c6ca; --mm-branch-line:#4c8b93; }
.mm-c3 { --mm-branch-text:#276b43; --mm-branch-fill:#ecf2ee; --mm-branch-border:#adc7b8; --mm-branch-line:#578c6c; }
.mm-c4 { --mm-branch-text:#6b5d17; --mm-branch-fill:#f2f0ea; --mm-branch-border:#c7c1a7; --mm-branch-line:#8c814a; }
.mm-c5 { --mm-branch-text:#9a4a19; --mm-branch-fill:#f6efea; --mm-branch-border:#d9baa8; --mm-branch-line:#b0724c; }
.mm-c6 { --mm-branch-text:#ad3338; --mm-branch-fill:#f8eded; --mm-branch-border:#e0b1b3; --mm-branch-line:#bf6064; }
.mm-c7 { --mm-branch-text:#6547b0; --mm-branch-fill:#f1eef8; --mm-branch-border:#c4b9e1; --mm-branch-line:#876fc1; }
.mm-c8 { --mm-branch-text:#525d6b; --mm-branch-fill:#eff0f2; --mm-branch-border:#bdc1c7; --mm-branch-line:#78818c; }
```

- Neue Hauptäste bekommen reihum die nächste noch nicht benutzte Farbe (1 → 8, dann von vorn).
- Unterknoten erben die Farbe ihres Hauptasts für Äste, Badge und Fortschritts-Pill. Ihre Fläche bleibt neutral (`--mm-node-bg`). Ein Unterknoten kann eine eigene Farbe bekommen; dann färbt sich sein Teilbaum (Äste), seine Fläche bekommt einen 3 px Farbbalken links (`--mm-branch-line`, Radius innen = Knotenradius − 0).
- „Keine Farbe“ = Schiefer-Linie, neutrale Fläche.
- Farbe nie als einzige Information: Der Farbwähler zeigt Namen (Tooltip / VoiceOver).

---

## 4. Canvas, Knoten, Äste, Typografie

### 4.1 Canvas

- Grund `--mm-canvas`, darauf ein Punktraster: Punkt Ø 1,2 px, Abstand 24 Canvas-px, als `radial-gradient` auf einem Hintergrund-Layer, der mit dem Zoom mitskaliert. Unter Zoom 0,5 Raster ausblenden (Deckkraft linear 0,5 → 0,35 auf 0). Jeder 5. Punkt (`--mm-canvas-dot-major`) erst ab Zoom ≥ 0,75.
- Zoom von Hand: 0,25 – 3,0. Stufen für Knöpfe: 25, 50, 75, 100, 125, 150, 200, 300 %. „Einpassen“ darf bis 0,10 herausgehen und lässt 48 px Rand zu allen schwebenden Leisten. Unter 0,25 ist „−“ ausgegraut, „+“ springt auf 0,25. Beim ersten Öffnen am Desktop nie unter 0,60 (sonst 0,60 mit Zentralknoten mittig).
- Pan: ein Finger auf leerer Fläche / Leertaste halten + Ziehen (auch über Knoten, der Editor bleibt zu) / mittlere Maustaste (auch über Knoten, die Auswahl wird dabei nicht eingefügt) / Trackpad-Scroll. Zoom: zwei Finger / ⌘ + Scroll / Pinch auf dem Trackpad. `touch-action: none` auf dem Canvas, der Rest der Seite scrollt nicht.
- Startlayout: Zentralknoten in der Mitte, Hauptäste abwechselnd rechts und links (rechts zuerst), Kinder rechts bzw. links des Elternknotens; vertikaler Abstand zwischen Geschwistern 12 px, horizontaler Abstand Eltern-Rand → Kind-Rand 56 px (Hauptäste 72 px).

### 4.2 Knoten-Geometrie

| | Zentralknoten | Hauptast (Ebene 1) | Unterknoten (≥ 2) |
|---|---|---|---|
| Radius | 18 px | 14 px | 10 px |
| Padding (v / h) | 14 / 20 px | 10 / 16 px | 8 / 12 px |
| Mindestgröße | 160 × 56 px | 112 × 44 px | 56 × 36 px (Trefferfläche ≥ 44 px hoch) |
| Max. Breite Text | 360 px | 320 px | 280 px |
| Max. Breite mit Display-Formel | 560 px | 520 px | 480 px |
| Schrift | 21/28 px, 650 | 17/22 px, 600 | 16/22 px, 400 |
| Fläche | `--mm-node-root-bg` | `--mm-branch-fill` | `--mm-node-bg` |
| Rahmen | keiner | 1,5 px `--mm-branch-border` | 1 px `--mm-node-border` |
| Text | `--mm-node-root-text` | `--mm-branch-text` | `--mm-node-text` |
| Schatten | `--mm-shadow-node` | `--mm-shadow-node` | `--mm-shadow-node` (Hover: `-hover`) |

- **16 px ist die kleinste Knoten-Schrift.** Darunter zoomt iOS beim Fokus ins Feld. Der Editor hat exakt dieselbe Schriftgröße und Zeilenhöhe wie der Knoten, damit beim Wechsel nichts springt. Er übernimmt auch Breite und Umbruch vom angezeigten Text (unsichtbarer Spiegeltext in derselben Rasterzelle) und wächst nur mit dem Text. Die elternseitige Kante bleibt beim Tippen stehen. Formel-Bausteine und Live-Vorschau liegen am Desktop über der Kontextleiste (6.3), nie am Knoten. Ausnahme: Formelknoten zeigen beim Bearbeiten den Quelltext und können ihre Größe dabei ändern.
- **Dynamisches Wachstum:** Breite = Inhalt + Padding, gedeckelt auf „Max. Breite Text“; darüber bricht Text um, die Höhe wächst. Enthält der Knoten eine Display-Formel (Etappe 2, KaTeX), gilt die größere Max-Breite; noch breitere Formeln scrollen im Knoten horizontal (`overflow-x: auto`, 4 px Scrollbar, kein Umbruch). Inline-Formeln verhalten sich wie Text. Größe per `ResizeObserver` messen; das Layout verschiebt die Geschwister mit `--mm-dur-normal` (`transform`, nicht `top/left`).
- KaTeX-Vorbereitung: Formeln erben `color: currentColor`, Schriftgröße 1,05 em des Knotentexts, `line-height` für Display-Formeln 1,3, vertikales Padding im Knoten dann 10 px.
- **Selektiert:** `box-shadow: 0 0 0 2px var(--mm-canvas), 0 0 0 4px var(--mm-node-selected-ring), <Knotenschatten>`. Unterknoten zusätzlich `--mm-node-selected-bg`. Mehrfachauswahl: gleicher Ring, ohne Fläche.
- **Fokus per Tastatur:** wie Selektiert (ein Ring, keine zweite Markierung).
- **Drop-Target (Umhängen):** Fläche `--mm-node-drop-bg`, Rahmen 2 px gestrichelt `--mm-node-drop-border` (Strichmuster 5/4), Knoten skaliert auf 1,03. Beim Umsortieren zwischen Geschwistern statt dessen eine 3 px Einfügelinie (`--mm-node-drop-insert`, Radius Pill, 8 px länger als der breiteste Nachbar). Der gezogene Knoten folgt dem Finger mit `--mm-node-ghost-opacity` und `--mm-shadow-node-drag`.
- **Erledigt:** Text `--mm-node-text-done`, keine Durchstreichung (Formeln bleiben lesbar), Checkbox gefüllt.

### 4.3 Äste (Kanten Eltern → Kind)

Kubische Bézier-Kurve in SVG, ein `<path>` je Kante, in einem SVG unter den Knoten:

```
P0 = Ausgangspunkt: Mitte der zugewandten Seite des Elternknotens
     (Zentralknoten: Mitte links/rechts; sonst rechter/linker Rand, vertikal mittig)
P3 = Endpunkt: Mitte der zugewandten Seite des Kindknotens
dx = P3.x − P0.x
P1 = (P0.x + 0,5·dx, P0.y)
P2 = (P3.x − 0,5·dx, P3.y)
d  = "M P0 C P1 P2 P3"
```

| Kante | Strichstärke | Farbe |
|---|---|---|
| Zentral → Hauptast | 3 px | `--mm-branch-line` des Hauptasts |
| Hauptast → Ebene 2 | 2 px | `--mm-branch-line` |
| ab Ebene 3 | 1,5 px | `--mm-branch-line` |

`stroke-linecap: round; fill: none; vector-effect: non-scaling-stroke` erst ab Zoom < 0,5 (sonst skaliert die Stärke mit). Erledigte Teilbäume: Linie Deckkraft 0,85 hell (Kontrast 2,55–3,45 auf Canvas; bei „Kontrast erhöhen“ 1,0) und 0,70 dunkel (Kontrast 3,52–4,84 auf Canvas). Erledigter Text auf Hauptästen nutzt `--mm-text-secondary` (hell 5,30–5,56, dunkel 6,25–6,81), Kästchenränder auf Hauptästen nutzen `--mm-branch-line` (hell 3,07–4,33, dunkel 5,12–7,18). Platzhalter in Suche und Notiz nutzen `--mm-text-secondary` (hell 5,55–6,04, dunkel 7,04), Suchmarkierungen `--mm-text` (hell 14,3, dunkel 10,7). Der Ast endet sichtbar am Knotenrand (Knoten liegen darüber, deckend).

### 4.4 Querverbindungen

- Kurve: kubische Bézier zwischen den passenden Seiten beider Knoten, in Web und macOS gleich berechnet (`crossLinks.ts`, `BezierCurve.swift`, gemeinsame Testfälle). Mehrere Verbindungen an einer Seite verteilen sich, parallele laufen in getrennten Bögen, und die Linie weicht Knoten dazwischen aus, soweit das einfach möglich ist.
- Strich 1,5 px, `--mm-link`, `stroke-dasharray: 6 4`, runde Enden. Optional Pfeilspitze am Ziel: offenes Dreieck, 8 × 8 px, 1,5 px, gleiche Farbe.
- Beschriftung (optional, max. 40 Zeichen): Pill bei t = 0,5 der Kurve, bei Platzmangel etwas daneben, `--mm-text-meta` 12/16 px, 500, Padding 2 / 8 px, Radius Pill, Grund `--mm-link-label-bg`, 1 px `--mm-border-subtle`, Text `--mm-link-label-text` (7,0:1 hell / 6,4:1 dunkel). Die Linie wird unter der Pill unterbrochen (Pill ist deckend).
- Selektierte Verbindung: Strich 2,5 px, `--mm-node-selected-ring`, Griffe (Ø 12 px, Fläche `--mm-surface`, 2 px Ring) an beiden Enden.
- Neue Verbindung anlegen: „Verbindung“ wählen → Hinweis-Toast („Zielknoten anklicken · Esc zum Abbrechen“ am Desktop, „Tippe auf das Ziel“ am iPhone; an den Verbindungsmodus gekoppelt) → gestrichelte Vorschaulinie folgt dem Finger/Zeiger → Klick/Tippen auf Zielknoten (auch in der Gliederung). Esc / „Abbrechen“ beendet. Im Details-Panel springt ein Klick auf die Verbindung zum anderen Knoten, der Stift bearbeitet die Beschriftung.

### 4.5 Checkbox und Fortschritts-Pill

- **Checkbox** (pro Knoten optional, links vom Text, 8 px Abstand): 18 × 18 px, Radius 5 px, Rahmen 1,5 px `--mm-border-control`, Fläche transparent. Erledigt: Fläche `--mm-success`, Haken 2 px, Farbe `#ffffff` (Hell) bzw. `#151517` (Dunkel). Trefferfläche 44 × 44 px (Pseudo-Element, ragt über den Knoten hinaus). Animation: Haken zeichnet sich in 180 ms (`stroke-dashoffset`).
- **Fortschritts-Pill** an jedem Knoten mit abhakbaren Nachfahren, rechts im Knoten nach dem Text (8 px Abstand), vertikal mittig: Text „3/5“, `--mm-text-micro` 11 px / 600, `font-variant-numeric: tabular-nums`, Höhe 20 px, Padding 0 / 7 px, Radius Pill, Grund `--mm-pill`, Text `--mm-text-secondary`. Alle erledigt: Grund `--mm-success-soft`, Text `--mm-success-text`, davor Haken 10 px; am Zentralknoten deckend mit `--mm-pill-done-root-bg` und `--mm-pill-done-root-text`, weil er die umgekehrte Helligkeit hat (5,2:1 in beiden Modi). Gezählt werden alle abhakbaren Nachfahren, nicht nur direkte Kinder. VoiceOver: „3 von 5 erledigt“.

### 4.6 Einklapp-Badge

- Sitzt an der Ausgangsseite des eingeklappten Knotens, 6 px Abstand, vertikal mittig, genau dort, wo die Äste beginnen würden.
- Text „+4“ (Anzahl aller verborgenen Nachfahren), 12 px / 600, tabular-nums. Höhe 22 px, Mindestbreite 22 px, Padding 0 / 7 px, Radius Pill. Fläche `--mm-surface`, Rahmen 1,5 px `--mm-branch-line`, Text `--mm-branch-text` (bzw. `--mm-text-secondary` ohne Farbe).
- Ein kurzer Aststummel (12 px, Stärke wie die Kante) verbindet Knoten und Badge.
- Tippen auf das Badge klappt aus. Trefferfläche 44 × 44 px. Ausgeklappte Knoten zeigen kein Badge; Einklappen geht über Aktionsleiste / Kontextleiste / Tastatur.

### 4.7 Typografie der Oberfläche

| Rolle | Größe / Zeile | Gewicht | Einsatz |
|---|---|---|---|
| Large Title | 28 / 34 | 700 | Startbildschirm iPhone „Mindmaps“ |
| Title | 22 / 28 | 700 | Dialogtitel iPhone, Papierkorb-Kopf |
| Headline | 17 / 22 | 600 | Listentitel iPhone, Dialogtitel Desktop |
| Body | 15 / 20 | 400 | iPhone-Listen, Dialogtext |
| Callout | 13 / 18 | 400 | Desktop-UI, Seitenleiste, Menüs |
| Meta | 12 / 16 | 500 | Zeitstempel, Knotenzahl, Verbindungslabel |
| Micro | 11 / 13 | 600 | Pills, Badges, Beschriftung der Aktionsleiste (10/12 px, 500 erlaubt nur dort) |

- Inter mit `font-feature-settings: var(--mm-font-features)`; Ziffern in Zählern immer `tabular-nums`.
- Letter-Spacing: ab 20 px −0,01 em, sonst 0.
- Inhalt läuft am oberen Fensterrand unter der Topbar in 72 px weich aus: Pseudo-Element mit `linear-gradient(var(--mm-canvas) 0 / 94 %, 66 %, 28 %, 0 %)` – einziger erlaubter Verlauf neben Schatten. Nur auf Listen-Ansichten, nicht über dem Canvas.

---

## 5. iPhone-Layout (Basis 375 × 812 px)

Viewport: `<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, interactive-widget=resizes-visual">`. Alle Ränder rechnen die Safe Area ein (`--mm-safe-top/-right/-bottom/-left`), auch seitlich. Rand zu schwebenden Flächen: 8 px seitlich, 8 px oben/unten über der Safe Area.

**Wann diese Oberfläche gilt:** Fenster schmaler als 768 px, oder Touch-Gerät mit weniger als 500 px Höhe (iPhone im Querformat). Die Bedingung steht nur in `utils/screen.ts`. Sie setzt `mm-mobile` oder `mm-desktop` an `<html>`, daran hängt auch das CSS. Keine eigene Media Query für die Breite (Ausnahme: engere Abstände unter 350 px). Beim Drehen bleiben Auswahl und Bildmitte.

### 5.1 Startbildschirm (Map-Übersicht)

```
┌───────────────────────────────┐ safe-top
│ Mindmaps                 [⋯] │  Large Title 28/34, linker Rand 16 px; ⋯ = Glas-Kreis 44 (Theme, Papierkorb, Hilfe)
│ [ Suchen                    ] │  Suchfeld 36 hoch, Radius 10, Grund --mm-pill
│                               │
│  ANGEPINNT                    │  Meta 12, 600, --mm-text-secondary, Versalien +0,04 em
│ ┌───────────────────────────┐ │
│ │● Mechanik I         3/12 │ │  Zeile 64 hoch, Grund --mm-surface, Gruppe Radius 14
│ │  vor 2 Std. · 24 Knoten   │ │  Titel 17/600, Meta 12 --mm-text-secondary
│ ├───────────────────────────┤ │  Trennlinie 0,5 px --mm-border-subtle, ab 44 px Einzug
│ │● Analysis – Folgen        │ │  ● = Farbpunkte der ersten 3 Hauptäste (8 px, 3 px Abstand)
│ └───────────────────────────┘ │
│  ZULETZT                      │  die 5 zuletzt geöffneten
│  ALLE                         │  alphabetisch
│  [🗑 Papierkorb · 3        ›] │  letzte Zeile der Liste, 48 hoch, Text --mm-text-secondary
│                               │
│ ┌──────────────┬────────────┐ │  Glas-Leiste unten, 64 hoch, Radius 22, Rand 8 px
│ │ + Neue Mindmap│ Schnellnotiz│ │  zwei Knöpfe je 48 hoch, Radius 14 (= 22 − 8)
│ └──────────────┴────────────┘ │
└───────────────────────────────┘ safe-bottom + 8
```

- **„Neue Mindmap“** (gefüllt, `--mm-accent`, Text Weiß 17/600): legt eine Map auf dem Gerät an, öffnet den Canvas, Zentralknoten steht im Bearbeiten-Modus mit Tastatur. **1 Tap bis zum Tippen**, ohne auf den Server zu warten und auch ohne Netz. Die Map geht im Hintergrund an den Server.
- **„Schnellnotiz“** (Tönung `--mm-glass-btn`, Text `--mm-text-on-glass`): hängt einen neuen Hauptast an die Map „Schnellnotizen“ und öffnet direkt den Editor. **1 Tap bis zum Tippen.** Dauert das Laden, steht auf dem Knopf „Öffnet…“ (gleiche Größe), und was schon getippt wird, landet im Knoten. Ist der Server nicht erreichbar oder antwortet er 4 s nicht, öffnet sich stattdessen der Dialog „Schnellnotiz“: ein Textfeld je Notiz, jeder Buchstabe wird sofort auf dem Gerät gesichert, „Weitere Notiz“, „Fertig“. Unter ANGEPINNT steht dann „2 Notizen warten auf Übertragung“, antippbar und bearbeitbar. Sie werden von selbst als Hauptäste angehängt, nie doppelt.
- Kaltstart: iOS beendet Apps im Hintergrund. Die installierte App öffnet auf dem iPhone wieder die Map, in der sie verlassen wurde, wenn das keine 30 Minuten her ist. „Zurück“ führt dann zum Startbildschirm. Wer zuletzt auf dem Startbildschirm war, landet dort. Im Browser gilt das nicht.
- Zeile antippen öffnet die Map. Wischen nach links: „Papierkorb“ (rot, 88 px breit). Tippen auf die Zeile oder daneben deckt ihn wieder zu. „⋯“ und langes Drücken (500 ms) öffnen ein Sheet mit dem Titel der Map: Anpinnen, Umbenennen, Duplizieren, In den Papierkorb. Am Desktop dieselben Einträge als Menü.
- **Abschnitte**, gleich auf Startseite und in der Seitenleiste:
  - ANGEPINNT: alphabetisch. „Schnellnotizen“ steht dort immer, als erste Zeile und ohne „Anpinnen“ im Menü.
  - ZULETZT: die 5 auf diesem Gerät zuletzt geöffneten Maps, neueste oben, ohne angepinnte. Erst ab 6 Maps.
  - ALLE: jede Map, alphabetisch, Zahlen nach Wert („Kapitel 2“ vor „Kapitel 10“).
- **Listen stehen still.** Schreiben und Speichern sortieren nichts um, nur Öffnen ändert ZULETZT. Beim Anpinnen bleibt die benutzte Zeile an ihrer Stelle auf dem Bildschirm.
- Anpinnen ändert weder Revision noch Änderungsdatum der Map und gilt auf allen Geräten. Es braucht Verbindung: Ohne sie springt der Eintrag zurück, „Anpinnen geht nur mit Verbindung.“
- Zurück aus einer Map stehen Suchtext und Rollposition noch so da.
- Änderungen, die noch nicht beim Server sind: Meta beginnt mit „Noch nicht übertragen“ statt der Zeit, bei einem Konflikt mit „Auch woanders geändert“; in der Seitenleiste steht dafür ein Punkt `--mm-warn`. Eine neue Map, die der Server noch gar nicht kennt, erklärt bei Bild, Skizze, Duplizieren und Löschen: „Geht erst mit Verbindung. Diese Mindmap ist noch nicht übertragen.“
- Ohne Verbindung zeigt die Seite sofort die zuletzt bekannte Liste. Maps, die nie auf diesem Gerät offen waren, sind abgeblendet, Meta „Nur mit Verbindung“. Wurde noch nie eine Liste geladen: „Keine Verbindung“ statt „Noch keine Mindmap“.
- Ist der Server nicht erreichbar, steht neben dem Titel ein Punkt `--mm-warn` mit „Offline“, bei einem Fehler „Serverfehler“. Der Platz ist dort immer frei, die Liste verschiebt sich nicht.
- Leerer Zustand: zentriert „Noch keine Mindmap“ (Headline), darunter der Knopf „Neue Mindmap“ (Tönung). Keine Illustration.
- Papierkorb-Ansicht: Kopf „Papierkorb“ (Title 22) mit Zurück; Zeilen wie oben, Meta „Gelöscht am 27.12.2026 · 12 Knoten“; Antippen zeigt den Inhalt als Baum-Vorschau mit „Löschen“ (mit Abfrage) und „Wiederherstellen“; Wischen nach rechts = „Wiederherstellen“ (Akzent), nach links = „Löschen“ (rot, mit Abfrage, Abschnitt 8.3). Unten Glas-Leiste mit einem Knopf „Papierkorb leeren“ (Text `--mm-text-on-glass`, Symbol rot) – nur sichtbar, wenn nicht leer.

### 5.2 Canvas-Ansicht

**Topbar** (schwebend, oben, `top: calc(env(safe-area-inset-top) + 8px)`, 8 px seitlich): drei Glasflächen, *eine* gemeinsame Höhe 44 px.

| Element | Maß | Inhalt |
|---|---|---|
| Zurück | Kreis 44 × 44 | Chevron links 20 px, `aria-label="Zurück zur Übersicht"` |
| Titel-Kapsel | 44 hoch, max. 375 − 2·8 − 2·44 − 2·8 = 223 px, Padding 0 / 14 px | Titel 15/600, einzeilig, Ellipse; rechts 8 px Speicherstatus-Punkt (Abschnitt 8.1). Tippen = Titel umbenennen |
| Menü | Kreis 44 × 44 | „⋯“: Sheet mit Einpassen, Theme (System/Hell/Dunkel), Suchen, Papierkorb, Hilfe |

**Aktionsleiste** (schwebend unten, `bottom: calc(env(safe-area-inset-bottom) + 8px)`, Breite 375 − 16 = 359 px, Höhe 60 px, Radius 22, Glas `bar`). Innenabstand 6 px; Knöpfe 44 × 48 px, Radius 16 (= 22 − 6), Abstand 2 px; Icon 22 px über Beschriftung 10/12 px, 500.

Mit gewähltem Knoten:

```
[↶][↷] │ [Kind] [Daneben] [Text] [Erledigt] [Mehr]
```

| Knopf | Icon | Beschriftung | Aktion |
|---|---|---|---|
| Rückgängig | Pfeil gegen Uhr | – (nur Icon, 40 breit) | Undo |
| Wiederholen | Pfeil mit Uhr | – (40 breit) | Redo |
| Kind | Knoten + Ast nach rechts | „Kind“ | neues Kind, sofort im Editor |
| Daneben | zwei Knoten übereinander | „Daneben“ | neues Geschwister darunter, sofort im Editor |
| Text | Stift | „Text“ | Knoten bearbeiten |
| Erledigt | Kreis mit Haken | „Erledigt“ | Checkbox umschalten (zeigt Haken, wenn erledigt) |
| Mehr | „⋯“ | „Mehr“ | Sheet „Knoten“ |

Trennlinie zwischen Undo/Redo und Knotenaktionen: 1 px × 28 px, `--mm-glass-divider`, 4 px Rand. Breite gesamt: 6 + 40 + 2 + 40 + 9 + 5 × 44 + 4 × 2 + 6 = 331 px → mittig in 359 px.

Sheet „Knoten“ (aus „Mehr“): oben die 8 Farbtupfer plus „Keine“ in 9 gleichen Spalten (je 28 px, unter 350 px Breite 24, Trefferfläche ganze Spalte × 44, Auswahl = 2 px Ring mit 2 px Abstand); darunter Zeilen 52 px: **Einklappen / Ausklappen**, **Verbindung**, **Checkbox entfernen**, **Notiz**, **Duplizieren**, **Löschen** (rot, unten, abgesetzt). Farbe ist damit 2 Taps entfernt; die zuletzt benutzte Farbe sitzt zusätzlich als Long-Press auf „Mehr“.

**Sheets:** Glas `sheet`, Radius 28 oben, höchstens 86 % der Höhe. Der Kopf bleibt beim Scrollen stehen: Griff 36 × 5 px, darunter Titel (17/600) und rechts „Fertig“ (44 px hoch). Am ganzen Kopf lässt sich das Sheet herunterziehen. Es folgt dem Finger, schließt ab 80 px oder bei schnellem Wisch (über 0,5 px/ms) und federt sonst in 180 ms zurück.

**Zurück (Randgeste oder Taste):** schließt zuerst das oberste Sheet, Menü oder Fenster, je Geste genau eines, erst danach die Mindmap. Es wirkt wie Esc: Notizen werden gespeichert, eine Skizze mit neuen Strichen fragt nach. Der Zurück-Knopf der Topbar geht denselben Weg im Verlauf zurück und legt keinen neuen Eintrag an.

**Notiz:** „Notiz“ im Sheet und das Notizsymbol am Knoten öffnen ein Sheet mit Knotentext, Textfeld (16 px) und „Fertig“. Leer hat das Feld sofort den Fokus, sonst nicht, damit man die Notiz erst lesen kann. Schließen speichert, als ein Rückgängig-Schritt.

**Eingabefelder** haben auf Touch-Geräten mindestens 16 px Schrift, auch auf dem iPad. Darunter zoomt iOS beim Fokus. Knöpfe, Leisten, Zeilen und Vorschaubilder lassen sich nicht markieren.

**Tastatur:** Sheets und Dialoge stehen immer ganz über der Tastatur. Fenster mit Suchfeld sitzen auf dem iPhone oben, das Feld bewegt sich beim Öffnen der Tastatur nicht. Suchtreffer in der Mindmap gelten nur als sichtbar, wenn sie zwischen Suchfeld und Tastatur liegen.

Ohne Auswahl: `[↶][↷] │ [+ Ast] [Einpassen] [Suchen]` – „+ Ast“ hängt einen Hauptast an den Zentralknoten und öffnet den Editor.

Gesten auf dem Canvas: Tippen = wählen, Doppeltippen auf Knoten = bearbeiten, Doppeltippen auf leere Fläche = an dieser Stelle auf 100 % zoomen (legt keine Knoten an). Langes Drücken auf Knoten (300 ms) = Ziehen beginnt (haptisch über `navigator.vibrate(8)` wo verfügbar). Was das Ziehen bewirkt, steht in 6.3 unter „Verschieben“; „Position zurücksetzen“ (nur bei frei verschobenen Knoten) steht unter „Mehr“, „Automatisch anordnen“ im „⋯“-Menü oben.

### 5.3 Bildschirmtastatur (`visualViewport`)

```js
const vv = window.visualViewport;
function keyboardInset() {
  return Math.max(0, window.innerHeight - (vv.height + vv.offsetTop));
}
vv.addEventListener('resize', onViewportChange);
vv.addEventListener('scroll', onViewportChange);
```

Beim Bearbeiten (Tastatur offen, `keyboardInset() > 80`):

1. **Aktionsleiste verschwindet** (Deckkraft + 12 px nach unten, 180 ms).
2. **Editor-Leiste erscheint** direkt über der Tastatur: Glas `bar`, Höhe 48 px, Radius Pill, 8 px seitlich, Unterkante 8 px über der Tastatur:
   `transform: translateY(calc(var(--vv-bottom) - 48px - 8px))` mit `--vv-bottom = vv.offsetTop + vv.height` (per JS gesetzt, `position: fixed; top: 0`).
   Inhalt (Knöpfe 40 hoch, Radius Pill): links `[Kind] [Daneben] [☐]`, rechts `[Fertig]` (gefüllt, `--mm-accent`, Weiß 15/600, 72 px breit). Mitte reserviert: Slot `data-slot="formula"` (in Etappe 1 leer, `display: none`).
3. **Eine Kamerafahrt je Bearbeitung** (260 ms, `--mm-ease-out`), sobald die Tastatur da ist, spätestens nach 350 ms. Sie bewegt nur, was nötig ist: Der Knoten liegt danach zwischen Topbar und Leisten (16 px Abstand zur obersten, auch zur Formelvorschau), seitlich mit Platz für seine volle Breite. Zoom < 1,0 steigt für die Dauer auf 1,0. Beim Tippen folgt die Kamera erst, wenn der Knoten sonst verdeckt wäre; passt er nicht ganz hinein, bleibt die Stelle sichtbar, an der getippt wird. Danach geht es zurück zum alten Ausschnitt. Läge der Knoten dort außerhalb, wird so wenig wie möglich verschoben. Wer selbst schiebt, behält seinen Ausschnitt. „Kind“ und „Daneben“ sind blass, solange ein neuer Knoten leer ist.
4. **Etappe 2 – Formel-Leiste:** eine zweite Kapsel (Glas `bar`, 44 hoch) stapelt sich 8 px über der Editor-Leiste und enthält eine waagrecht scrollende Symbolreihe (∫ ∂ ∇ √ ^ _ α β … ) sowie „Formel“-Umschalter. Im Querformat stehen beide Kapseln nebeneinander, und die Topbar ist beim Bearbeiten ausgeblendet. Glaszahl im Editiermodus damit: Topbar (3 Formen, zählen als 1 gemeinsame Gruppe) + Editor + Formel = 3.
5. Return-Taste: `enterkeyhint="done"` → Fertig. Zeilenumbruch im Knoten nur über die Editor-Leiste (Etappe 2: „↵“-Knopf) – auf dem iPhone selten nötig.
6. Wird die Tastatur geschlossen (Wischen), gilt der Text als übernommen; die Aktionsleiste kehrt zurück.
7. **Fenster- oder App-Wechsel** (auch Desktop, auch Gliederung): Der Text wird gespeichert, der Editor bleibt mit Cursor und Auswahl offen. Weitertippen nach der Rückkehr schreibt an derselben Stelle weiter.

---

## 6. Desktop-Layout (ab 1280 × 800 px)

```
┌────────────────────────────────────────────────────────────────────────────┐
│┌──────────┐ ┌──────────────────────────────┐        ┌─────────────────────┐│ 12 px
││ Mindmaps+│ │[▤] Mechanik I    ● Gespeichert│        │↶ ↷ │ − 100 % + ⤢ │ ◐ ?││ Topbar 40 hoch
││ [Suchen] │ └──────────────────────────────┘        └─────────────────────┘│
││          │                                                                 │
││ ● Mech…  │                ( Canvas, volle Fensterfläche )                  │
││ ● Analy… │                      ┌──────────┐                                │
││          │                      │  Knoten  │                                │
││          │                      └──────────┘                                │
││ 🗑 Papierkorb 3       [+ ⊕ ☐ ● ⌄ ⤳ fx ⋯]  ← Kontextleiste, fest            │
│└──────────┘                                                                 │
└────────────────────────────────────────────────────────────────────────────┘
```

### 6.1 Seitenleiste

- Glas `panel`, schwebend: links/oben/unten 12 px Abstand, Breite 240 px, Radius 22. Der Canvas liegt **unter** ihr (deshalb Glas).
- Kopf 44 px: „Mindmaps“ 13/600 + Knopf „Neu“ (28 × 28, Radius 8, `--mm-glass-btn`, ⌘⌥N). Suchfeld 32 hoch, Radius 10 (= 22 − 12), `--mm-glass-btn`.
- Zeilen 32 px, Radius 11, Padding 0 / 10 px: Farbpunkt 8 px (erste Hauptast-Farbe), Titel 13/400 einzeilig, rechts Meta „3/12“ in `--mm-text-on-glass-secondary`. Aktive Zeile: `--mm-glass-btn-active`, Titel 600; beim Öffnen einer Map kommt sie ins Bild. Abschnitte wie auf dem Startbildschirm (§ 5.1), Meta 11/600, Versalien. Bei Hover und Fokus steht rechts „⋯“ mit demselben Zeilenmenü, statt der Meta an derselben Stelle. Abgeschnittene Titel zeigt der Tooltip ganz.
- Fußzeile: „Papierkorb“ mit Anzahl, „Einstellungen“.
- Einklappen (⌥⌘S oder Knopf ▤ ganz links in der Topbar): Leiste gleitet nach links aus dem Bild (360 ms `--mm-ease-out`, nur `transform`), Topbar-Gruppe links rückt nach. Zustand in `localStorage` (`mm.sidebar`). Unter 1100 px Fensterbreite startet sie eingeklappt.
- „Einpassen“ und das Zentrieren rechnen die Seitenleiste als belegte Fläche ein.

### 6.2 Topbar

Zwei Glas-Kapseln `bar`, Höhe 40, Radius Pill, oben 12 px, Knöpfe 32 × 32, Radius Pill, Abstand 2 px, Innenabstand 4 px.

- **Links** (beginnt 12 px rechts der Seitenleiste bzw. 12 px vom Rand): Seitenleisten-Knopf ▤ · Titel 15/600 (Klick = umbenennen, exakte Breite ohne Springen, max. 360 px) · Speicherstatus (feste Breite, Punkt 8 px + Text 12/500 `--mm-text-on-glass-secondary`) · Ansicht-Umschalter. Unter 1100 px (mit offener Seitenleiste unter 1280 px) wechselt die Topbar in den Kompaktmodus (nur Status-Punkt mit Tooltip, Umschalter als Symbole, Theme und Hilfe im „⋯“-Menü); unter 1100 px öffnet die Seitenleiste unterhalb der Topbar über dem Canvas (kein Glas auf Glas) und schließt nach Auswahl.
- **Rechts** (12 px vom Rand): Rückgängig, Wiederholen │ Verkleinern, Zoom-Wert („100 %“, 52 px breit, tabular-nums, Klick = Menü mit Stufen), Vergrößern, Einpassen, Automatisch anordnen (ausgegraut, solange nichts frei verschoben ist) │ Theme (Menü System/Hell/Dunkel) · Tastenkürzel „?“ · Details (⌥⌘I, blendet den Inspektor ein).

### 6.3 Kontextaktionen

- **Kontextleiste**, fest unten mittig angedockt: Glas `bar`, Höhe 36, Radius Pill, 12 px über dem Fensterrand. Knöpfe 28 × 28 mit Tooltip (Name + Kürzel): Kind, Daneben, Erledigt, Farbe (Popover mit 8 Tupfern 24 px + „Keine“, öffnet nach oben), Einklappen, Verbindung, fx, Mehr (Menü nach oben).
  - **Jeder Knopf behält seinen Platz.** Die Leiste steht immer da: ohne Auswahl, beim Bearbeiten, beim Verschieben und Zoomen, mit offenem Inspektor. Was gerade nicht geht, ist ausgegraut (Deckkraft 0,38, `aria-disabled` statt `disabled`, damit der Tastaturfokus bleibt), nie entfernt.
  - **Beim Bearbeiten** nehmen Klicks in der Leiste dem Editor den Fokus nicht. „Kind“ und „Daneben“ übernehmen zuerst den Text; solange ein neuer Knoten leer ist, sind sie ausgegraut. „fx“ öffnet die Formel-Bausteine; Bausteine und Live-Vorschau erscheinen als deckende Fläche 8 px über der Leiste. Verdecken sie den bearbeiteten Knoten, rückt die Karte.
  - **Lage:** Fenstermitte. Sie weicht nur so weit aus, dass sie Seitenleiste und Inspektor nicht berührt. Ist das Fenster dafür zu schmal, endet der Inspektor über der Leiste.
  - „Einpassen“ und Sprünge zu Knoten rechnen die Leiste als belegte Fläche ein.
- **Verschieben:** Knoten ziehen (Maus ab 5 px, iPhone nach langem Drücken). Loslassen auf einem Knoten hängt ihn dort ein, zwischen Geschwistern sortiert ihn um, auf freier Fläche bleibt er genau dort liegen (`manualPosition`). Unterknoten kommen mit, mit ⌥ beim Ziehen bleiben sie stehen. Esc bricht das Ziehen ab, die Auswahl bleibt. Frei verschobene Knoten behalten ihren Platz, bis „Position zurücksetzen“ (Kontextmenü) oder „Automatisch anordnen“ (⇧⌘L, alle Knoten) sie zurückholt. Jeder Schritt ist ein Undo-Schritt.
- **Rechtsklick** auf Knoten: Kontextmenü (deckend, Radius 12, Zeilen 28 px, 13 px, Kürzel rechts in `--mm-text-on-glass-secondary`) mit allen Aktionen, gruppiert: Bearbeiten / Struktur / Darstellung / Löschen.
- **Details** (optional, ⌥⌘I): Glas `panel`, rechts schwebend, 320 px, Radius 22, 12 px Rand. Reihenfolge in Web und macOS gleich (alles mit wechselnder Höhe steht unten): Name/Text, Notiz (deckendes Textfeld), Farbe und Aufgabe (Checkbox, Erledigt, Einklappen), Formel (Mac), Bilder & Skizzen, Paperless, Querverbindungen, Erstellt/Geändert.

Glaszahl Desktop: Seitenleiste + Topbar (beide Kapseln = 1 Gruppe) + Kontextleiste = 3; mit Inspektor 4; mit Toast 5. Menüs, Popover, Suchleiste und die Formelfläche sind deshalb deckend (`--mm-glass-solid`), kein Glas.

### 6.4 Tastenkürzel

| Aktion | Kürzel |
|---|---|
| Kind anlegen | Tab |
| Daneben anlegen, darunter / darüber | ↵ / ⇧↵ |
| Bearbeiten | Leertaste antippen (beginnt beim Loslassen) oder F2 (Tippen eines Zeichens beginnt Bearbeiten und ersetzt den Text) |
| Text übernehmen und Bearbeiten beenden / Auswahl aufheben | Esc (Verwerfen: danach ⌘Z) |
| Text übernehmen und Kind anlegen | Tab (im Editor) |
| Zeilenumbruch im Knoten | ⇧↵ (im Editor) |
| Navigieren | ← → ↑ ↓ |
| Erledigt umschalten | ⌘↵ |
| Einklappen / Ausklappen | ⌘← / ⌘→ |
| Farbe setzen | 1 – 8, 0 = keine |
| Verbindung | ⌘L |
| Reihenfolge unter Geschwistern ändern | ⌥↑ / ⌥↓ |
| Automatisch anordnen | ⇧⌘L |
| Knoten frei verschieben / ohne Unterknoten | Ziehen / ⌥ + Ziehen |
| In den Papierkorb / löschen | ⌫ oder Entf |
| Rückgängig / Wiederholen | ⌘Z / ⇧⌘Z |
| Vergrößern / Verkleinern / 100 % | ⌘+ / ⌘− / ⌘0 |
| Einpassen | ⇧1 |
| In dieser Mindmap suchen | ⌘F |
| In allen Mindmaps suchen | ⌘K |
| Neue Mindmap / Schnellnotiz | ⌥⌘N / ⇧⌥⌘N (⌘N gehört im Browser dem Browser) |
| Seitenleiste / Details | ⌥⌘S / ⌥⌘I |
| Bereich wechseln (Web) | F6 / ⇧F6 |
| Text oder Bild einfügen | ⌘V auf gewähltem Knoten |
| Tastenkürzel zeigen | ? |

**Schreibfluss** (Canvas und Gliederung gleich, wo nicht anders genannt):

- Getippter Text geht nie verloren: Esc, ↵, Tab, Klick daneben und Ansichtswechsel übernehmen ihn. ⌘Z stellt den vorherigen Text in einem Schritt wieder her. Das gilt für alle Textfelder der Mindmap (Knoten, Titel, Verbindungsbeschriftung), außer Suche und Einstellungen.
- Ein gerade angelegter Knoten, der leer bleibt, verschwindet beim Beenden spurlos (kein Undo-Schritt), die vorige Auswahl kommt zurück. Er bleibt, wenn er schon Kinder, eine Notiz, einen Anhang oder eine Verbindung hat. Bestehende Knoten, die jemand leert, bleiben immer.
- Anlegen und erster Text sind ein Undo-Schritt.
- Tab, „Kind“ und „Daneben“ tun nichts, solange der neue Knoten noch leer ist: Der Editor bleibt offen.
- Gliederung ohne offenen Editor: Alle Kürzel gelten auch hier, außer Zoom, Einpassen und Automatisch anordnen (⌘L wechselt zum Anlegen einer Querverbindung in die Mindmap). ↑ / ↓ gehen die sichtbaren Zeilen entlang. ← klappt ein und geht dann zum Elternknoten, → klappt aus und geht dann zum ersten Kind. Tab / ⇧Tab rückt die gewählte Zeile ein / aus, bei einem ersten Kind legt Tab ein Kind an. Die gewählte Zeile bleibt sichtbar.
- Gliederung im Editor: ↵ übernimmt und legt die nächste Zeile an. Tab / ⇧Tab rückt ein / aus, der Editor bleibt dabei offen; beim ersten Kind legt Tab ein Kind an.
- Gliederung auf dem iPhone: dieselben Leisten unten wie in der Mindmap, ohne „Einpassen“ und „Verbindung“; „Mehr“ enthält zusätzlich „Nach oben“, „Nach unten“, „Ausrücken“ und „Einrücken“, aber nicht „Position zurücksetzen“. Auswählen und Bearbeiten verschieben weder Zeilen noch Text. Die bearbeitete Zeile bleibt 12 px über Leisten, Formelvorschau und Tastatur.

**Suche und Sprünge:** ⌘F durchsucht alle Knoten in Baumreihenfolge, auch in eingeklappten Ästen. ⌘F und ⌘K wirken auch, während ein Knotentext bearbeitet wird oder die Mindmap noch lädt, und ⌘F bei offener Suche markiert deren Text. Was danach getippt wird, steht immer im Suchfeld, nie im Knoten. Beim Anspringen (⌘F, ⌘K, Öffnen mit Ziel) klappen die Äste darüber auf; das ist kein Undo-Schritt. Der Knoten wird gewählt und ins Bild geholt. Ein Zoom unter 75 % steigt dabei auf 75 %, sonst bleibt er. Beim Tippen in der Suche springt die Karte erst nach 250 ms Pause.

**Einfügen von Text:** Jede Zeile wird ein Kind des gewählten Knotens, Einrückung ergibt Ebenen. Listenzeichen („-“, „•“, „1.“) am Zeilenanfang entfallen, „[ ]“ und „[x]“ werden Checkboxen. Ein Undo-Schritt, höchstens 500 Zeilen.

**Einfügen von Bildern (Web):** Liegt Text neben dem Bild in der Zwischenablage, zählt der Text (Tabellen aus Excel). Ausnahmen: Das HTML enthält nur ein `<img>`, oder der Text besteht nur aus den Dateinamen. Mehrere Bilder kommen alle an. Bei offenem Textfeld hängt das Bild am bearbeiteten Knoten, das Feld bleibt offen; ein neuer leerer Knoten bleibt dann bestehen.

**Ohne Auswahl** holt die erste Taste (Pfeile, ↵, F2, ein Zeichen) nur den zuletzt gewählten Knoten zurück und ändert nichts; Tab bewegt den Fokus dagegen normal weiter. Beginnt das Bearbeiten per Taste, kommt der Knoten ins Bild. Bei offener Tastenhilfe oder offenem Menü wirkt nur Esc; Esc schließt Menüs und behält die Auswahl. Knotentasten gelten im Web nur, wenn der Fokus auf Karte/Gliederung (oder `body`) liegt; Klicks auf Leistenknöpfe behalten diesen Fokus (`mousedown` mit `preventDefault`), sodass schnelles Weitertippen erhalten bleibt.

**Strg + Mausrad:** Eine Raste zoomt um etwa ein Fünftel, nie mehr. Zwei-Finger-Zoom am Trackpad bleibt stufenlos.

**Auswahl nach Änderungen:** Löschen wählt den nächsten Knoten an derselben Stelle, sonst den vorigen, sonst den Elternknoten. Rückgängig und Wiederholen wählen den betroffenen Knoten und holen ihn ins Bild.

Unter Windows/Linux: ⌘ → Strg, ⌥ → Alt. **Tastenkürzel-Hilfe:** Glas-`sheet`-Dialog 600 px breit, Radius 24, Titel „Tastenkürzel“ (17/600), zwei Spalten, Tasten als `<kbd>`: Höhe 22, Padding 0 / 6 px, Radius 6, Grund `--mm-surface`, 1 px `--mm-border-medium`, Unterkante 2 px `--mm-border-medium`, 12/600.

---

## 7. macOS 10.15 (AppKit)

Grundlage ist `paperless-mac/docs/GLASS-DESIGN.md`. Wo diese Datei nichts sagt, gilt jene. Keine SwiftUI, keine APIs ab macOS 11 (kein `NSImage(systemSymbolName:)`, kein `NSGlassEffectView`, kein `NSBezierPath.cgPath` – das ist macOS 14; eigene Umwandlung schreiben).

### 7.1 Fenster und Aufbau

- `NSWindow` mit `.fullSizeContentView`, `titlebarAppearsTransparent = true`, `titleVisibility = .hidden`. Mindestgröße 900 × 600 pt. Fensterrahmen (`setFrameAutosaveName("MainWindow")`), Ansicht (Mindmap/Gliederung) und Details-Leiste werden in `UserDefaults` gemerkt.
- Hierarchie (unten → oben): `MindmapCanvasView` / `OutlineView` (ganzes Fenster) → Seitenleiste → Topbar-Gruppen → schwebende Werkzeugleiste → Details-Leiste → Toast.
- **Seitenleiste:** klappt auf eine schmale Leiste mit Kürzeln ein, sie verschwindet nie ganz. Fensterknöpfe und Einklapp-Knopf (⌥⌘S) stehen darin untereinander auf derselben Achse und bewegen sich beim Ein- und Ausklappen nicht. Im Vollbild rückt der Knopf an die Stelle der Fensterknöpfe.
- **Canvas:** selbst zeichnende `NSView` (`MindmapCanvasView`, `wantsLayer = true`, `layerContentsRedrawPolicy = .onSetNeedsDisplay`) mit eigener Kamera (`zoomScale`, `canvasOrigin`, Mathematik in `CameraMath` in `MindmapCore`). Zoom von Hand 0,25 – 3,0, „Einpassen“ bis 0,10, erste Ansicht ≥ 0,60 auf den Mittelknoten. Punktraster, Bézier-Äste, Querverbindungen, Knoten, Checkboxen, Fortschritts-Pills, Einklapp-Badges, Anhänge und Paperless-Chips werden direkt über CoreGraphics in `draw(_:)` gezeichnet; VoiceOver-Knotenzeilen (`NSAccessibilityElement`) entstehen nur auf Abfrage.
- **Knotentext:** direkte Zeichnung im Canvas, Bearbeitung über einen wiederverwendeten `InlineEditorTextView` (`NSTextView`) als Overlay in gleicher Schrift und wachsender Größe bei festem Eltern-Anker. Schrift: `NSFont.systemFont(ofSize:weight:)` 21/17/16 pt (Systemschrift ist kein Marken-Asset; Inter wird auf dem Mac nicht mitgeliefert, damit Ziffern/Breiten nativ wirken). Layout misst in `LayoutEngine` (`MindmapCore`).
- **Farben:** zentrale Tokens in `DesignTokens.swift` (`MindmapPalette`, `BranchColorTokens`, exakt die Hexwerte aus Abschnitt 2 und 3) sowie dynamische `NSColor(name:dynamicProvider:)` (ab 10.15) über `MindmapTheme` für Live-Wechsel zwischen Hell und Dunkel.
- **Icons:** eigene Vektor-Icons in `VectorIcons.swift` (16er-Raster auf 18 pt, Strich 1,35 pt, runde Enden, gefüllte Form für „aktiv“).

### 7.2 Glas-Zuordnung (höchstens 5 `NSVisualEffectView`)

| Fläche | Glasart | `material` | Form / Radius | Dahinter |
|---|---|---|---|---|
| Seitenleiste | `panel` | `.sidebar` | 232 pt breit, eingeklappt 68 pt, Rand 10 pt, Radius 22, Zeilen Radius 11 | Canvas |
| Topbar-Gruppen (links Titel/Status, rechts Undo/Redo/Theme) | `bar` | `.hudWindow` | Kapseln 34 hoch, **eine** gemeinsame Materialansicht, auf die Umrisse maskiert (`GlassBackdropView`) | Canvas |
| Zoom-/Werkzeugleiste | `bar` | `.hudWindow` | Kapsel 38 hoch, unten mittig, 16 pt über dem Fensterrand | Canvas |
| Inspektor | `panel` | `.sidebar` | 300 pt, schwebend Radius 12 (= 22 − 10), als Spalte 22 | Canvas |
| Toast / Konflikt-Hinweis | `bar` | `.hudWindow` | Kapsel 36 hoch | Canvas |
| Dialoge (Konflikt, Löschen, Tastenkürzel) | `sheet` | `.popover` | Radius 24, eigenes Fenster | Fenster darunter |

Alle Ansichten: `blendingMode = .withinWindow`, `state = .active`, Tönung als Unteransicht darüber:

| Tönung | Hell | Dunkel |
|---|---|---|
| `bar` | `#FFFFFF` 56 % | `#1C1C20` 66 % |
| `panel` | `#F4F4F8` 62 % | `#1B1B1F` 68 % |
| `sheet` | `#FAFAFC` 74 % | `#202024` 76 % |

Lichtkante, Lichtsaum, Haarlinie und zweiteilige Schatten exakt nach GLASS-DESIGN.md („Aufbau einer Glasfläche“), als geteiltes, 9-teilig gedehntes Bild je Radius/Erscheinungsbild/Pixeldichte.

| Ansicht | Dauerhaft | Höchstens |
|---|---|---|
| Canvas, Seitenleiste breit oder schmal | 3 (Seitenleiste, Topbar, Werkzeugleiste) | 5 mit Inspektor und Toast |
| Papierkorb / Übersicht (ohne Canvas) | 1 (Seitenleiste); Topbar dort **deckend** (`bgSidebarSolid` = `#f2f2f5` / `#222226`), da nichts dahinter liegt | 3 |

Die Demo-Prüfung `checkGlass` (übernehmen) zählt mit. **Keine Kontextleiste am Knoten** auf dem Mac – sie wäre die sechste Fläche. Die Leiste „Beschriften / Löschen“ an einer gewählten Querverbindung ist deshalb deckend; sie und das Beschriftungsfeld halten Abstand zu Seitenleiste, Topbar, Werkzeugleiste und Inspektor. Statt dessen:

- Die **Werkzeugleiste** unten hat immer dieselben Knöpfe in derselben Reihenfolge und Breite: `[−] [100 %] [+] [Einpassen] [Automatisch anordnen] │ [Kind] [Daneben] [Bearbeiten] [Erledigt] [Farbe ▾] [Einklappen] [Verbindung] [Löschen]`. Inhalt wechselt nicht mit der Auswahl, nicht verfügbare Knöpfe werden ausgegraut. Ausnahme: „Kind“ bleibt ohne Auswahl aktiv und legt einen Hauptast an (Tooltip „Hauptast anlegen“). Knöpfe 30 × 30 pt, Radius Kapsel, Tooltip mit Kürzel. Sie steht in der Fenstermitte und weicht nur so weit aus, dass sie die Seitenleiste nicht berührt (`CameraMath.toolbarCenterX`); der Inspektor endet immer 64 pt über dem Fensterrand.
- **Rechtsklick** → `NSMenu` (Systemmaterial, eigenes Fenster, zählt nicht).
- **Hauptmenü** mit allen Kürzeln aus 6.4 (`keyEquivalent`), dort gilt ⌘N = Neue Mindmap, ⇧⌘N = Schnellnotiz.

### 7.3 Pflichten aus paperless-mac

- Jede Ansicht mit Schatten, Lichtkante oder Fokusring (Knoten-Auswahlring, Glasflächen, Kontrollen) ruft in `layout()` **`letOverflow()`** auf; Mausflächen über `followMouse()` / `visibleBounds`, nie `.inVisibleRect`.
- Text auf Glas nur `textOnGlass` (`#1c1c1e` / `#f5f5f7`) und `textOnGlassSecondary` (`#4f4f56` / `#bdbdc4`).
- Bewegung: Federn `marker` (Auswahl-Ring), `appear` (Kontext-/Werkzeugleiste, Toast, neue Knoten wachsen aus dem Elternknoten), `shell` (Seitenleiste, Inspektor). Nur `transform`, `opacity`, `bounds`, `position`; umkehrbar ab `presentation()`.
- `NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency` → deckende Flächen; `…ShouldIncreaseContrast` → deckend + kräftige Linie; `…ShouldReduceMotion` → keine Wege. Wechsel ohne Neustart (`GlassEnvironment` übernehmen).
- Schalter ⌥⌘G (Glas aus) wie in paperless-mac.

---

## 8. Zustände und Dialoge

### 8.1 Speicherstatus

Punkt 8 px in der Titel-Kapsel (iPhone: nur Punkt, Tippen zeigt einen Toast mit dem Text; Desktop/Mac: Punkt + Text 12/500 in `…on-glass-secondary`). Farbe nie allein: Punktform wechselt mit.

| Zustand | Punkt | Text | Verhalten |
|---|---|---|---|
| Gespeichert | gefüllt `--mm-success` | „Gespeichert“ | Tooltip „Zuletzt gespeichert um 14:32“ |
| Speichert… | Ring 1,5 px `--mm-accent`, pulsiert Deckkraft 1 → 0,35 (1,2 s, ohne bei „Bewegung reduzieren“) | „Speichert…“ | erscheint erst nach 400 ms, damit es bei schnellem Speichern nicht flackert |
| Offline zwischengespeichert | Halbkreis gefüllt `--mm-warn` | „Offline gespeichert“ | Tooltip/Toast: „Auf diesem Gerät gesichert. Wird übertragen, sobald du online bist.“ |
| Server nicht erreichbar, nichts geändert | wie Offline | „Offline“ | „Server nicht erreichbar. Du siehst den zuletzt geladenen Stand.“ |
| Server-Fehler (5xx) | wie Offline | „Server-Fehler“ | „Server-Fehler, neuer Versuch läuft. Auf diesem Gerät gesichert.“ Abstand 2, 5, 15, dann 60 s |
| Speicher des Browsers voll und Server nicht erreichbar | Dreieck `--mm-danger` | „Nicht gesichert“ (als Knopf) | bleibender Hinweis „Nicht gesichert. Speicher voll.“; Verlassen der Seite fragt nach |
| Vom Server abgelehnt (400, 413) | Dreieck `--mm-danger` | „Nicht gespeichert“ (als Knopf) | kein neuer Versuch bis zur nächsten Änderung; bleibender Hinweis |
| Mindmap gibt es auf dem Server nicht mehr (404) | Dreieck `--mm-danger` | „Gelöscht“ (als Knopf) | kein neuer Versuch; bleibender Hinweis „Diese Mindmap wurde gelöscht.“ |
| Konflikt | Dreieck `--mm-danger` | „Konflikt“ (als Knopf) | Klick öffnet den Konflikt-Dialog; zusätzlich der bleibende Hinweis „Diese Mindmap wurde woanders geändert. · Ansehen“, auch beim Öffnen mit einem alten Konflikt |

Grundsatz: Eine Eingabe wird nie still verworfen, und der Status behauptet nie „Gespeichert“ oder „Offline gespeichert“, wenn das nicht stimmt.

**Offene Felder (Web):** Was in Knoten, Gliederung, Titel oder Notiz getippt wird, ist nach 300 ms Pause auf dem Gerät gesichert, beim Weitertippen jede Sekunde. Ein Absturz kostet also höchstens die letzte Sekunde. Das Feld bleibt dabei offen, und alles bis zum Verlassen ist ein Schritt für Rückgängig. In der Notiz am Desktop endet ein Schritt auch nach 2 s Pause.

Gesichert wird unterwegs nur der Text selbst, nicht die ganze Mindmap. In die Mindmap und zum Server kommt er, wenn das Feld verlassen wird oder die App in den Hintergrund geht. Nur die Notiz am Desktop schreibt jeden Buchstaben gleich in die Mindmap. Nach einem Absturz steht der Text beim nächsten Öffnen wieder an seinem Platz, als ein Schritt für Rückgängig. Gibt es den Knoten nicht mehr oder hat er inzwischen einen anderen Text, wird daraus eine Schnellnotiz, mit einem Toast, der bleibt: „Dein letzter Text passte nicht mehr in seine Mindmap. Er liegt in „Schnellnotizen“.“

**Zustände mit Dreieck** brauchen eine Entscheidung. Ihr Hinweis ist ein Toast mit „Ansehen“, der bleibt, bis man darauf reagiert oder sich das Problem löst. Kurze Toasts verdecken ihn nur vorübergehend. Er erscheint auch auf der Startseite, dann mit dem Titel der Mindmap. „Ansehen“ und der Status öffnen den Dialog, von selbst öffnet er sich nie:

- Gelöscht: „Diese Mindmap wurde gelöscht. Deine letzten Änderungen sind noch hier.“ → **„Als neue Mindmap speichern“** (↵), „Verwerfen“, „Später“.
- Abgelehnt und Speicher voll: Grund in einem Satz → **„Als Datei sichern“** (↵, Freeplane-Datei), „Später“.

**Abgleich mit anderen Geräten (Web):** Die offene Mindmap wird mit dem Server verglichen, wenn das Fenster wieder sichtbar wird oder den Fokus bekommt, wenn die Verbindung zurück ist (höchstens alle 5 s) und alle 60 s bei sichtbarem Fenster. Ist der Server neuer und hier nichts offen, wird der Inhalt ersetzt; Ausschnitt, Zoom und Auswahl bleiben, Rückgängig beginnt neu, Toast „Vom anderen Gerät aktualisiert“. Mit offenen Änderungen wird nie ersetzt, dann meldet das Speichern den Konflikt. Steht der Cursor in einem Textfeld, wartet der Abgleich, bis es verlassen ist.

**Mehrere Tabs (Web):** Jeder Tab sichert seine ungesendeten Änderungen für sich und rührt die eines anderen offenen Tabs nicht an. Ist ein Tab geschlossen oder abgestürzt, übernimmt der nächste seine Änderungen: beim Start, bei der Rückkehr ins Fenster und mit neuer Verbindung. Sie werden normal gesendet, auf dem Bildschirm erscheinen sie sofort, außer es wird gerade Text bearbeitet. Gibt es für eine Mindmap mehrere, kommen sie nacheinander, jede endet gespeichert oder als Konflikt. Ohne HTTPS fragt ein Tab die anderen und wartet knapp eine Sekunde auf Antwort. Ein Tab, den das System schlafen gelegt hat, gibt Übernommenes beim Aufwachen ab und zeigt den Stand vom Server.

### 8.2 Konflikt-Dialog

Glas `sheet`, Scrim `--mm-scrim`. Desktop: 760 × max. 640 px, Radius 24, Padding 24. iPhone: Sheet über volle Höhe minus 12 px oben, Radius 28 oben.

- Titel: „Zwei Fassungen“ (Headline 17/600 bzw. Title 22 iPhone).
- Text: „Diese Mindmap wurde auf einem anderen Gerät geändert, während du hier gearbeitet hast. Wähle, was gelten soll.“
- **Zwei Spalten** (Desktop) nebeneinander, je deckende Karte `--mm-surface`, Radius 14 (= 24 − 10), 1 px `--mm-border-subtle`:
  - Kopf: „Dieses Gerät“ / „Andere Fassung“ (13/600) + Meta „Geändert heute, 14:32 · 26 Knoten“.
  - Vorschau: nicht bedienbare Miniatur der Map (Höhe 220 px, Grund `--mm-canvas`, Einpassen), geänderte Knoten mit Akzent-Ring, Knoten, die nur diese Fassung hat, mit `--mm-success`-Ring. Darunter bis zu 5 Zeilen mit Knotentiteln.
- **Zusammenfassung** unter dem Text (12/500, secondary): „nur hier: 2 Knoten · nur dort: 1 Knoten, 1 Bild · verschieden: 3 Knoten, Titel“. Keine Fassung gilt als die ältere, deshalb nie „neu“ oder „entfernt“. Querverbindungen, Bilder und Dokumente zählen mit.
- iPhone: statt Spalten ein Segmentschalter „Dieses Gerät | Andere Fassung“ (32 hoch) über einer Vorschau.
- **Aktionen** (Desktop rechts unten nebeneinander, iPhone gestapelt, je 50 hoch, volle Breite):
  1. **„Beide behalten“** – gefüllt `--mm-accent`, Standard (↵). Die andere Fassung wird als „Titel (andere Fassung, 29.12.)“ gespeichert, diese bleibt offen. Bilder bekommt die Kopie mit.
  2. „Diese behalten“ – Tönung, überschreibt die andere.
  3. „Andere übernehmen“ – Tönung, verwirft lokale Änderungen (die lokale Fassung landet im Papierkorb, also umkehrbar). Klappt das Sichern nicht, bleibt der Dialog offen und nichts wird verworfen.
- **Immer der neueste Stand:** Beim Öffnen und vor jeder Aktion wird die andere Fassung neu geladen. Hat sie sich geändert, zeigt der Dialog sie und meldet: „Die andere Fassung wurde gerade noch geändert. Bitte noch einmal wählen.“ Meldungen stehen an der Stelle des Textes oben, damit die Knöpfe nicht wandern.
- „Später“ (Text-Knopf links bzw. Esc) schließt; der Status bleibt „Konflikt“, Bearbeiten bleibt möglich.
- **Nie mitten ins Tippen:** Der Dialog öffnet sich nur auf „Ansehen“ oder über den Status. Offener Text im Knoten wird vorher übernommen. Der Fokus liegt auf dem Dialog selbst, die Leertaste tut dort nichts, Eingaben in den ersten 400 ms werden ignoriert. Das gilt auch für die Dialoge aus § 8.1.

### 8.2a Verlauf (Web)

- Befehl „Verlauf…“ im Menü der Mindmap, Titel „Verlauf · Titel“.
- **Liste** nach Tagen gruppiert („Heute“, „Gestern“, „Samstag, 27.12.2026“). Je Stand die Uhrzeit groß (17/600), die Knotenzahl und was danach geschah: „danach 12 Knoten entfernt, 3 hinzugefügt“. Der gesuchte Stand ist also der mit dieser Zeile, nicht der darunter. Revisionsnummern stehen nirgends. „Heute“ und „gestern“ richten sich hier und in den Listen nach Kalendertagen, nicht nach Stunden.
- **Vorschau** daneben (iPhone: darunter) als eingerückte Liste, Kopf „Stand von heute, 14:32“. Lange Mindmaps werden gekürzt („… 51 weitere Knoten“), jeder Ast, der heute fehlt, steht aber immer mit seinem Knopf und den Knoten darüber da.
- **Ast zurückholen:** Knoten, die es heute nicht mehr gibt, stehen in der Vorschau in `--mm-danger`, der Kopf nennt ihre Zahl („12 fehlen heute“), und die Vorschau rollt zum ersten. Der oberste Knoten jedes fehlenden Astes hat den Knopf „Ast zurückholen“. Der Ast kommt an seine alte Stelle, gibt es den Elternknoten nicht mehr, als Hauptast an die Mitte. Ein Schritt für Rückgängig, Toast „Ast zurückgeholt · Rückgängig“. Knoten, die nur verschoben wurden, bleiben, wo sie sind.
- Lädt etwas nicht: ein Satz und „Erneut versuchen“. Auf dem iPhone schließt nur das ✕, kein zweiter Knopf „Schließen“.
- **„Diesen Stand wiederherstellen“** ist eine normale Änderung: Rückgängig (⌘Z) führt zurück. Toast „Stand von heute, 14:32 wiederhergestellt · Rückgängig“. Vorher wird alles Ungesendete übertragen, damit der jetzige Stand auch im Verlauf liegt. Geht das nicht, ist der Knopf gesperrt, daneben steht „Erst möglich, wenn alles übertragen ist.“

### 8.3 Papierkorb und Löschabfragen

- **Map in den Papierkorb:** ohne Abfrage; Toast „In den Papierkorb gelegt · Rückgängig“ (5 s).
- **Knoten löschen:** ohne Abfrage, Undo; Toast „Knoten gelöscht · Rückgängig“ nur, wenn er Kinder hatte („Knoten und 4 Unterknoten gelöscht“).
- Einträge bleiben im Papierkorb, bis jemand sie endgültig löscht. Von selbst wird nichts gelöscht.
- **Endgültig löschen** (einzeln):
  - Titel: „Endgültig löschen?“
  - Text: „„Mechanik I“ und alle 42 Knoten werden entfernt. Das lässt sich nicht rückgängig machen.“
  - Knöpfe: „Abbrechen“ (Tönung, hat den Fokus, Esc) und „Löschen“ (gefüllt `--mm-danger`, Weiß). Kein Standard auf ↵ für „Löschen“.
- **Papierkorb leeren:** Titel „Papierkorb leeren?“, Text „3 Mindmaps werden endgültig entfernt. Das lässt sich nicht rückgängig machen.“, Knöpfe „Abbrechen“ / „Leeren“ (rot).
- Abfrage-Dialog: Glas `sheet`, 400 px breit (iPhone: 343 px, zentriert), Radius 24, Padding 24, Titel 17/600, Text 15/20 secondary, Knöpfe 44 hoch, Radius 14 (= 24 − 10), Abstand 8. Auf dem Mac `NSAlert`-artig im eigenen `DialogPanel` (siehe paperless-mac).

### 8.4 Toasts

Glas `bar`, Kapsel 36 hoch (iPhone 44), Padding 0 / 16 px, Text 13/500 `--mm-text-on-glass`, Aktion als Textknopf 13/600 in `--mm-text-on-glass` mit Unterstreichung 1 px. iPhone: 8 px über der Leiste unten, in jeder Ansicht. Desktop: mittig 10 px über der Kontextleiste, auch wenn sie ausgegraut ist; ohne Leiste (Startseite, Gliederung) 16 px über dem Rand (Mac: über der Werkzeugleiste). Höchstens zwei Zeilen. Erscheinen: 94 → 100 %, 14 px Weg, 140 ms Blende. Dauer 4 s, mit Aktion 5 s, bei Hover mit der Maus und bei Fokus angehalten. „Rückgängig“ im Toast gilt nur für die gemeldete Änderung: Bei der nächsten Änderung schließt er. Hinweise nach § 8.1 bleiben stehen.

### 8.4a Fehler (Web)

- **Fehler sieht nie aus wie „leer“.** „Papierkorb ist leer“, „Noch keine Mindmap“ und „Keine Treffer“ stehen nur nach einer Antwort des Servers. Sonst: „Papierkorb konnte nicht geladen werden“ bzw. „Mindmaps konnten nicht geladen werden“ und „Erneut versuchen“. Was schon geladen ist, bleibt stehen.
- **Eine Mindmap lässt sich nicht öffnen:** Gibt es sie nicht mehr, „Diese Mindmap gibt es nicht mehr. Vielleicht liegt sie im Papierkorb.“ mit „Papierkorb öffnen“ als Hauptknopf, sonst der Grund mit „Erneut versuchen“. Daneben „Zur Übersicht“.
- **Texte kommen aus einer Stelle** (`utils/errorText.ts`), je Fehlercode des Servers ein deutscher Satz, der sagt, was man tun kann. Texte des Servers oder des Browsers werden nie angezeigt.

### 8.5 Verhalten von Dialogen und Menüs (Web)

Alle Dialoge und Sheets nutzen `DialogShell`, alle Menüs `Menu`. Keine eigenen Esc- oder Klick-Handler daneben.

- **Dialog:** Der Fokus geht sofort hinein (Eingabefeld, sonst der Dialog selbst), Tab kreist darin, beim Schließen kehrt er zum Auslöser zurück. Esc schließt nur den obersten. Solange einer offen ist, tun alle Kürzel der Seite nichts, auch ⌘K.
- **Klick daneben** schließt nur, wenn auch das Drücken daneben begann. Wer Text markiert und außerhalb loslässt, behält den Dialog.
- **Trefferlisten** (Suche, Dokumente): Der Fokus bleibt im Feld, ↑/↓ wählen, ↵ nimmt die Zeile mit Akzentrahmen, sie bleibt im sichtbaren Bereich. Zeilen werden nie zusammengedrückt.
- **Skizze:** Ist etwas gezeichnet, schließt ein Klick daneben nie, und Esc, ✕ und „Abbrechen“ fragen „Skizze verwerfen?“ mit „Weiterzeichnen“ (Fokus) und „Verwerfen“. Lässt sich eine Skizze nicht laden, sind Zeichnen und Speichern gesperrt („Erneut versuchen“). Weiterbearbeiten legt eine neue Datei an, die alte bleibt für Rückgängig und Verlauf. Grafiken ohne eigene Strichdaten lassen sich nur ansehen.
- **Menü:** Der erste Eintrag hat den Fokus, ↑/↓ laufen um, Pos1/Ende, ↵. Esc, Tab, ein Klick daneben oder ein zweiter Klick auf den Auslöser schließen. Es ist immer nur eines offen, und keine Taste erreicht die Karte.

### 8.6 Bilder hochladen und löschen (Web)

- Ein Bild gehört zu der Map und dem Knoten, bei denen es gewählt wurde, auch wenn inzwischen eine andere Map offen ist. Dann nennt der Toast den Titel: „Bild zu „Titel“ hinzugefügt“.
- Während des Hochladens steht im Knoten eine Kachel in der Größe des Bilds (136 × 84 px), in der Gliederung ein Chip. Schlägt es fehl, bleibt sie mit „Nicht hochgeladen“ und „Erneut versuchen“ stehen, bis jemand sie verwirft.
- „Bild gelöscht“ und „Skizze gelöscht“ bieten „Rückgängig“ an. Die Datei bleibt auf dem Server, weil Rückgängig und frühere Stände sie brauchen.

### 8.7 Map-Wechsel (Web)

- Es gewinnt immer der letzte Klick. Eine späte Antwort öffnet nichts mehr.
- Zeile und Titel wechseln sofort. Bis die neue Map da ist, nimmt die alte keine Eingaben an. Dauert es länger als 200 ms, wird sie auf 35 % abgeblendet und „Lade Mindmap…“ erscheint.
- Kennt das Gerät den Stand, den der Server zuletzt hatte, steht die Map sofort da und wird im Hintergrund geprüft. Eine neuere Fassung ersetzt sie nur, solange nichts geändert ist und kein Editor offen ist („Vom anderen Gerät aktualisiert“). Sonst gilt der Konflikt-Dialog (§ 8.2). Ungesicherte Änderungen gehen immer vor.
- Jede Map öffnet auf diesem Gerät so, wie sie verlassen wurde: Ausschnitt, Auswahl und Ansicht (Mindmap oder Gliederung). Der Ausschnitt hängt am Knoten, der der Bildmitte am nächsten war (`ViewAnchor` in `utils/camera.ts`). Fehlt der Knoten, gilt der erste Blick. Ein Suchtreffer oder Link geht vor.
- Erster Blick: am Desktop die ganze Map. Auf dem iPhone steht der Zentralknoten links bei 20 px, daneben die rechten Hauptäste in voller Breite, bei wenigen auch in voller Höhe, Zoom 60 bis 100 %.
- Lässt sich eine Map nicht laden, erscheint die Fehlerseite statt der alten Map.
- Beim Wechsel schließen Bildansicht, Dokumentsuche und Verlauf. Eine angefangene Skizze bleibt offen und landet in ihrer Map.

### 8.8 Export und Druck (Web)

- **Bild und PDF** zeigen die ganze Mindmap auf Weiß, immer in den hellen Farben und ohne Punktraster, auch im Dunkelmodus. Eingeklappte Äste sind dabei. „Eingeklappte Äste weglassen“ (aus) steht nur da, wenn etwas eingeklappt ist.
- Bilder werden vorher geladen und passen in 240 × 160 px. Fehlt eines, steht dort ein gestrichelter Rahmen „Bild fehlt“, und der Toast sagt es: „PNG gespeichert. Ein Bild fehlt darin.“
- **„Als Gliederung drucken“** öffnet den Druckdialog mit echtem Text auf so vielen Seiten wie nötig: Hauptäste als Überschriften in ihrer Farbe, darunter die eingerückte Liste mit Aufgaben, Notizen, Bildern, gesetzten Formeln und Querverbindungen.
- Formeln stehen in Bild und PDF als Quelltext. Enthält die Mindmap welche, sagt der Dialog das.
- Alle Dateien entstehen auf dem Gerät aus der offenen Mindmap, auch ohne Verbindung und mit Ungesendetem. Sie heißen wie die Mindmap.
- Unter „Sicherung aller Mindmaps“ steht, was fehlt: Verlauf und Papierkorb.
- **Import von Text:** UTF-8, UTF-16 oder Windows-1252. Andere Dateien lehnt der Dialog ab: „Das ist keine Textdatei.“

### 8.9 Speichern und Zustände auf dem Mac

§ 8.1, § 8.2, § 8.2a und § 8.4a gelten auch hier, auch der Abgleich mit anderen Geräten. Er läuft zusätzlich beim Aufwachen des Rechners. Abweichend oder ergänzend:

- **Status:** immer neben dem Titel, mit fester Breite, damit nichts springt. Reicht der Platz nicht, bleibt der Punkt, der Text steht im Tooltip.
- **Demo-Modus:** „Demo, wird nicht gespeichert“. Beenden und der Wechsel zum Server fragen „Demo-Mindmaps exportieren?“, wenn dort etwas geändert wurde. Im Server-Modus öffnet sich nie eine Demo-Mindmap.
- **Ohne Server:** Schon gelesene Mindmaps liegen als Kopie auf dem Mac, je Server getrennt, und lassen sich öffnen. Die übrigen sind in der Liste ausgegraut. Ist keine Mindmap offen, steht an ihrer Stelle der Grund mit „Erneut versuchen“.
- **Beenden, Fenster schließen, Mindmap wechseln** übernehmen offenen Text und sichern vorher. Lässt sich etwas nicht sichern, fragt die App nach.
- **Toast:** höchstens 520 pt breit und drei Zeilen hoch. Mehrere erscheinen nacheinander.
- **Skizze:** bleibt offen, bis sie gespeichert ist. ⌘Z gilt den Strichen, ⌘↩ speichert.
- **Export als PNG:** zwei Pixel je Punkt, höchstens aber 600 Millionen Pixel (gut 1000 Knoten). Noch größere Mindmaps werden kleiner ausgegeben, und der Toast sagt es: „PNG-Bild verkleinert exportiert: Die Mindmap ist sehr groß, nur ein PDF bleibt ganz scharf“.
- **Rückgängig:** Steht der Cursor in einem Text, gilt ⌘Z nur diesem Text, auch wenn dort nichts mehr zurückzunehmen ist. Hinter einem Dialog ändert ⌘Z nie die Mindmap. Die Knöpfe oben gelten immer der Mindmap. In der Notiz endet ein Schritt nach 2 s Pause oder beim Verlassen des Feldes.

---

## 9. Bewegung und Barrierefreiheit (Web)

| Was | Dauer / Kurve |
|---|---|
| Auswahlring | 180 ms `--mm-ease-out` (Ring wächst von 0 auf 2 px) |
| Neuer Knoten | wächst aus dem Elternanschluss: Skalierung 0,85 → 1, Deckkraft 0 → 1, 260 ms `--mm-ease-spring` |
| Umlayout der Geschwister | 260 ms `--mm-ease-out`, nur `transform` |
| Einklappen | Kinder gleiten in den Elternknoten (Skalierung 0,6, Deckkraft 0), 260 ms; Badge blendet ein |
| Leisten erscheinen / gehen (iPhone) | 180 ms, 12 px Weg |
| Kontextleiste am Desktop | steht fest, keine Bewegung |
| Seitenleiste, Inspektor | 360 ms `--mm-ease-out` |
| Knöpfe | Druck: Skalierung 0,96, 100 ms |

- `prefers-reduced-motion: reduce` → alle Wege 0, nur Blenden ≤ 120 ms; Speichert-Puls aus.
- Jeder Knoten ist ein `role="treeitem"` mit `aria-label` (Text, Aufgabenstatus, Fortschritt, Notiz, eingeklappt/verborgen), `aria-level`, `aria-posinset`, `aria-setsize`, `aria-expanded` und `aria-checked` (bei Checkbox). Canvas und Gliederung sind `role="tree"` mit `tabIndex="0"`, `aria-label` = Map-Titel und `aria-activedescendant` auf den gewählten Knoten. Navigation per Pfeiltasten folgt der Baumstruktur, nicht der Bildschirmlage.
- Geschlossene Seitenleiste und Details-Leiste nutzen `visibility: hidden` (verzögert nach der Ausblend-Bewegung), damit Tab sie nicht erreicht.
- Ein immer vorhandener `role="status"`-Bereich meldet Toasts sowie ausschließlich die Zustandswechsel „Offline gespeichert“, „Konflikt“ und „Wieder verbunden“ (nie routinemäßiges „Gespeichert“).
- `prefers-contrast: more` und `forced-colors: active` verstärken Knotenränder, Nebentext, erledigte Äste und Auswahlringe bzw. System-Highlight-Outlines.
- Fokusring für Bedienelemente: `outline: 2px solid var(--mm-accent-text); outline-offset: 2px` (≥ 3:1 in beiden Modi).
- Alle Icon-Knöpfe haben `aria-label` (Deutsch) und Tooltip (Desktop, 500 ms Verzögerung, `--mm-tooltip-*`, 12/500, Radius 6, Padding 4 / 8).

---

## 10. Checkliste vor „fertig“

- [ ] Alle Farben kommen aus `--mm-*` bzw. `MindmapColors.swift`; kein Hexwert außerhalb der Token-Dateien.
- [ ] Hell und Dunkel einzeln geprüft: Startbildschirm, Canvas mit allen 8 Astfarben, Editor mit Tastatur, Konflikt-Dialog, Papierkorb.
- [ ] Text ≥ 4,5:1, Äste/Kontrollen ≥ 3:1 (Werte aus Abschnitt 2/3 nicht verändert oder neu gerechnet).
- [ ] Nie mehr als 5 Glasflächen gleichzeitig; kein Glas auf Glas; kein farbiger Text auf Glas.
- [ ] Safari 15 (iOS 15) zeigt Glas über `-webkit-backdrop-filter`; ohne Unterstützung und bei reduzierter Transparenz deckende Fallbacks.
- [ ] iPhone 375 px: kein waagrechtes Scrollen, alle Treffer ≥ 44 px, „Neue Mindmap“ und „Schnellnotiz“ in 1 Tap bis zum Tippen, Knoten bleibt beim Bearbeiten über Tastatur und Editor-Leiste.
- [ ] Knoten-Schrift ≥ 16 px; kein Zoom-Sprung beim Fokus auf iOS.
- [ ] Desktop 1280 px: Seitenleiste ein-/ausklappbar, alle Kürzel aus 6.4 funktionieren, Hilfe mit „?“.
- [ ] macOS 10.15: keine API ab macOS 11, `letOverflow()` überall mit Schatten/Ring, `checkGlass` grün, Reduce Transparency / Increase Contrast / Reduce Motion umgesetzt.
- [ ] Keine Apple-Marken-Assets, keine Verläufe außer Schatten und Inhalts-Auslauf, keine Emojis in der UI.
