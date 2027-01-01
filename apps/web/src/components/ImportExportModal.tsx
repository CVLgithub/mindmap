import React, { useLayoutEffect, useRef, useState } from 'react';
import type { MindmapDocument } from '@mindmap/core';
import { downloadAsFreeplane, downloadAsMarkdown } from '../utils/downloadMap';
import {
  exportZipUrl,
  importFreeplane,
  importMarkdown,
} from '../api/client';
import { exportMindmapAsPdf, exportMindmapAsPng } from '../utils/exportVisual';
import { decodeText } from '../utils/decodeText';
import { errorText } from '../utils/errorText';
import { hasMathSegments } from '../utils/math';
import { DialogShell } from './DialogShell';
import { IconClose, IconDownload, IconUpload } from './Icons';
import { PrintOutline } from './PrintOutline';

interface ImportExportModalProps {
  open: boolean;
  activeDoc: MindmapDocument | null;
  onImportedMap: (doc: MindmapDocument) => void;
  onToast: (message: string) => void;
  onClose: () => void;
}

export function ImportExportModal({
  open,
  activeDoc,
  onImportedMap,
  onToast,
  onClose,
}: ImportExportModalProps): React.ReactElement | null {
  const [tab, setTab] = useState<'export' | 'import'>(activeDoc ? 'export' : 'import');
  const [mdText, setMdText] = useState('');
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [skipCollapsed, setSkipCollapsed] = useState(false);
  const [printing, setPrinting] = useState<{
    key: number;
    doc: MindmapDocument;
    skipCollapsed: boolean;
  } | null>(null);
  const mdFileRef = useRef<HTMLInputElement | null>(null);
  const mmFileRef = useRef<HTMLInputElement | null>(null);

  // Before the first frame, otherwise the other tab flashes up and takes the focus with it
  useLayoutEffect(() => {
    if (!open) return;
    setTab(activeDoc ? 'export' : 'import');
    setError(null);
    setBusy(null);
    setSkipCollapsed(false);
    setPrinting(null);
    // Only when it opens: a save in the background must not switch the tab
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  if (!open) return null;

  const handleImportMarkdownSubmit = async (markdown: string, fallbackTitle?: string) => {
    if (!markdown.trim()) {
      setError('In der Datei steht kein Text.');
      return;
    }
    setBusy('import-md');
    setError(null);
    try {
      const created = await importMarkdown(markdown, fallbackTitle);
      setMdText('');
      onImportedMap(created);
      onClose();
    } catch (err) {
      setError(errorText(err, 'Import fehlgeschlagen.'));
    } finally {
      setBusy(null);
    }
  };

  const handleImportFreeplaneFile = async (file: File) => {
    setBusy('import-mm');
    setError(null);
    try {
      const xml = await file.text();
      const created = await importFreeplane(xml);
      onImportedMap(created);
      onClose();
    } catch (err) {
      setError(errorText(err, 'Import fehlgeschlagen.'));
    } finally {
      setBusy(null);
    }
  };

  const handleVisualExport = async (kind: 'png' | 'pdf') => {
    if (!activeDoc) return;
    setBusy(kind);
    setError(null);
    try {
      const run = kind === 'png' ? exportMindmapAsPng : exportMindmapAsPdf;
      const missing = await run(activeDoc, { skipCollapsed });
      const saved = `${kind.toUpperCase()} gespeichert`;
      if (missing === 0) onToast(saved);
      else onToast(`${saved}. ${missing === 1 ? 'Ein Bild fehlt' : `${missing} Bilder fehlen`} darin.`);
    } catch (err) {
      setError(errorText(err, 'Export fehlgeschlagen.'));
    } finally {
      setBusy(null);
    }
  };

  const nodes = activeDoc ? Object.values(activeDoc.nodes) : [];
  const hasCollapsed = nodes.some((node) => node.collapsed && node.childIds.length > 0);
  const hasFormulas = nodes.some((node) => hasMathSegments(node.text));

  return (
    <DialogShell
      className="mm-modal-lg"
      labelledBy="mm-io-title"
      onClose={onClose}
      canClose={busy === null}
    >
      <div className="mm-shortcuts-header">
        <h2 id="mm-io-title" className="mm-dialog-title">
          Import & Export
        </h2>
        <button
          type="button"
          className="mm-icon-btn"
          onClick={onClose}
          disabled={busy !== null}
          aria-label="Schließen"
        >
          <IconClose size={18} />
        </button>
      </div>

      <div className="mm-segmented mm-io-tabs" role="tablist">
        <button
          type="button"
          role="tab"
          aria-selected={tab === 'export'}
          className={`mm-segmented-btn${tab === 'export' ? ' is-active' : ''}`}
          onClick={() => setTab('export')}
        >
          Exportieren
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={tab === 'import'}
          className={`mm-segmented-btn${tab === 'import' ? ' is-active' : ''}`}
          onClick={() => setTab('import')}
        >
          Importieren
        </button>
      </div>

      {error && (
        <div className="mm-conflict-error" role="alert">
          {error}
        </div>
      )}

      {tab === 'export' ? (
        <div className="mm-io-body">
          {activeDoc && (
            <section className="mm-io-section">
              <div className="mm-sheet-label">Aktuelle Mindmap: {activeDoc.title}</div>
              <div className="mm-io-grid">
                <button
                  type="button"
                  className="mm-io-card"
                  onClick={() => downloadAsMarkdown(activeDoc)}
                >
                  <IconDownload size={18} />
                  <span className="mm-io-card-title">Markdown (.md)</span>
                  <span className="mm-io-card-desc">Eingerückte Liste & Aufgaben</span>
                </button>

                <button
                  type="button"
                  className="mm-io-card"
                  onClick={() => downloadAsFreeplane(activeDoc)}
                >
                  <IconDownload size={18} />
                  <span className="mm-io-card-title">Freeplane (.mm)</span>
                  <span className="mm-io-card-desc">Offenes XML-Mindmap-Format</span>
                </button>

                <button
                  type="button"
                  className="mm-io-card"
                  disabled={busy !== null}
                  onClick={() => void handleVisualExport('png')}
                >
                  <IconDownload size={18} />
                  <span className="mm-io-card-title">
                    {busy === 'png' ? 'Erzeuge PNG…' : 'Bild (.png)'}
                  </span>
                  <span className="mm-io-card-desc">Ganze Mindmap als Grafik</span>
                </button>

                <button
                  type="button"
                  className="mm-io-card"
                  disabled={busy !== null}
                  onClick={() => void handleVisualExport('pdf')}
                >
                  <IconDownload size={18} />
                  <span className="mm-io-card-title">
                    {busy === 'pdf' ? 'Erzeuge PDF…' : 'Dokument (.pdf)'}
                  </span>
                  <span className="mm-io-card-desc">Ganze Mindmap auf einer Seite A4</span>
                </button>

                <button
                  type="button"
                  className="mm-io-card mm-io-card--wide"
                  disabled={busy !== null}
                  onClick={() => {
                    setBusy('print');
                    setPrinting({ key: Date.now(), doc: activeDoc, skipCollapsed });
                  }}
                >
                  <IconDownload size={18} />
                  <span className="mm-io-card-title">
                    {busy === 'print' ? 'Bereite Druck vor…' : 'Als Gliederung drucken'}
                  </span>
                  <span className="mm-io-card-desc">
                    Gut lesbar auf mehreren Seiten, mit Notizen, Bildern und Formeln
                  </span>
                </button>
              </div>
              {hasCollapsed && (
                <label className="mm-io-option">
                  <input
                    type="checkbox"
                    checked={skipCollapsed}
                    disabled={busy !== null}
                    onChange={(e) => setSkipCollapsed(e.target.checked)}
                  />
                  <span>Eingeklappte Äste weglassen (Bild, PDF und Druck)</span>
                </label>
              )}
              {hasFormulas && (
                <p className="mm-io-hint">
                  Formeln stehen in Bild und PDF als Quelltext. In der gedruckten Gliederung sind sie
                  gesetzt.
                </p>
              )}
            </section>
          )}

          <section className="mm-io-section">
            <div className="mm-sheet-label">Komplettsicherung</div>
            <a
              href={exportZipUrl()}
              download="mindmaps-backup.zip"
              className="mm-btn mm-btn--primary mm-io-zip-btn"
            >
              <IconDownload size={17} />
              <span>Sicherung aller Mindmaps</span>
            </a>
            <p className="mm-io-hint">
              Enthält alle Mindmaps mit Bildern, so wie sie auf dem Server liegen. Verlauf und Papierkorb
              sind nicht dabei. Die App kann die Datei nicht wieder einlesen.
            </p>
          </section>
        </div>
      ) : (
        <div className="mm-io-body">
          <section className="mm-io-section">
            <div className="mm-sheet-label">Datei importieren</div>
            <div className="mm-io-file-row">
              <input
                ref={mdFileRef}
                type="file"
                accept=".md,.markdown,.txt,text/markdown,text/plain"
                hidden
                onChange={async (e) => {
                  const file = e.target.files?.[0];
                  e.target.value = '';
                  if (!file) return;
                  const text = decodeText(new Uint8Array(await file.arrayBuffer()));
                  if (text === null) {
                    setError('Das ist keine Textdatei.');
                    return;
                  }
                  const baseName = file.name.replace(/\.(md|markdown|txt)$/i, '');
                  await handleImportMarkdownSubmit(text, baseName);
                }}
              />
              <input
                ref={mmFileRef}
                type="file"
                accept=".mm,.xml,application/xml,text/xml"
                hidden
                onChange={async (e) => {
                  const file = e.target.files?.[0];
                  e.target.value = '';
                  if (!file) return;
                  await handleImportFreeplaneFile(file);
                }}
              />

              <button
                type="button"
                className="mm-btn mm-btn--tonal"
                disabled={busy !== null}
                onClick={() => mdFileRef.current?.click()}
              >
                <IconUpload size={16} />
                <span>Markdown oder Text</span>
              </button>
              <button
                type="button"
                className="mm-btn mm-btn--tonal"
                disabled={busy !== null}
                onClick={() => mmFileRef.current?.click()}
              >
                <IconUpload size={16} />
                <span>Freeplane (.mm)</span>
              </button>
            </div>
          </section>

          <section className="mm-io-section">
            <label htmlFor="mm-md-import-textarea" className="mm-sheet-label">
              Oder Text einfügen
            </label>
            <textarea
              id="mm-md-import-textarea"
              className="mm-inspector-textarea mm-io-textarea"
              rows={7}
              value={mdText}
              onChange={(e) => setMdText(e.target.value)}
              placeholder={'# Mein Thema\n- Hauptast 1\n  - [ ] Aufgabe A\n  - Unterpunkt B\n- Hauptast 2'}
            />
            <div className="mm-dialog-actions">
              <button
                type="button"
                className="mm-btn mm-btn--primary"
                disabled={busy !== null || mdText.trim().length === 0}
                onClick={() => void handleImportMarkdownSubmit(mdText)}
              >
                {busy === 'import-md' ? 'Importiere…' : 'Als Mindmap importieren'}
              </button>
            </div>
          </section>
        </div>
      )}
      {printing && (
        <PrintOutline
          key={printing.key}
          doc={printing.doc}
          skipCollapsed={printing.skipCollapsed}
          onPrinted={() => setBusy(null)}
        />
      )}
    </DialogShell>
  );
}
