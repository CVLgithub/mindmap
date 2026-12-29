import React, { useEffect, useRef, useState } from 'react';
import type { MindmapDocument } from '@mindmap/core';
import {
  exportFreeplaneUrl,
  exportMarkdownUrl,
  exportZipUrl,
  importFreeplane,
  importMarkdown,
} from '../api/client';
import { exportMindmapAsPdf, exportMindmapAsPng } from '../utils/exportVisual';
import { IconClose, IconDownload, IconUpload } from './Icons';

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
  const mdFileRef = useRef<HTMLInputElement | null>(null);
  const mmFileRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (!open) return;
    setTab(activeDoc ? 'export' : 'import');
    setError(null);
    setBusy(null);
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, activeDoc, onClose]);

  if (!open) return null;

  const handleImportMarkdownSubmit = async (markdown: string, fallbackTitle?: string) => {
    const trimmed = markdown.trim();
    if (!trimmed) {
      setError('Bitte Markdown-Text eingeben oder eine .md-Datei wählen.');
      return;
    }
    setBusy('import-md');
    setError(null);
    try {
      const created = await importMarkdown(trimmed, fallbackTitle);
      setMdText('');
      onImportedMap(created);
      onClose();
    } catch (err) {
      setError(
        err instanceof Error ? err.message : 'Markdown-Import fehlgeschlagen.',
      );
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
      setError(
        err instanceof Error ? err.message : 'Freeplane-Import (.mm) fehlgeschlagen.',
      );
    } finally {
      setBusy(null);
    }
  };

  const handleVisualExport = async (kind: 'png' | 'pdf') => {
    if (!activeDoc) return;
    setBusy(kind);
    setError(null);
    try {
      if (kind === 'png') {
        await exportMindmapAsPng(activeDoc);
        onToast('PNG gespeichert');
      } else {
        await exportMindmapAsPdf(activeDoc);
        onToast('PDF gespeichert');
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Export fehlgeschlagen.');
    } finally {
      setBusy(null);
    }
  };

  return (
    <div
      className="mm-scrim"
      role="presentation"
      onClick={(e) => {
        if (e.target === e.currentTarget && !busy) onClose();
      }}
    >
      <div
        className="mm-modal-lg mm-glass--sheet"
        role="dialog"
        aria-modal="true"
        aria-labelledby="mm-io-title"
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
                  <a
                    href={exportMarkdownUrl(activeDoc.id)}
                    download={`${activeDoc.id}.md`}
                    className="mm-io-card"
                  >
                    <IconDownload size={18} />
                    <span className="mm-io-card-title">Markdown (.md)</span>
                    <span className="mm-io-card-desc">Eingerückte Liste & Aufgaben</span>
                  </a>

                  <a
                    href={exportFreeplaneUrl(activeDoc.id)}
                    download={`${activeDoc.id}.mm`}
                    className="mm-io-card"
                  >
                    <IconDownload size={18} />
                    <span className="mm-io-card-title">Freeplane (.mm)</span>
                    <span className="mm-io-card-desc">Offenes XML-Mindmap-Format</span>
                  </a>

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
                    <span className="mm-io-card-desc">Hochauflösende 2× Grafik</span>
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
                    <span className="mm-io-card-desc">Druckfertige Seite (2×)</span>
                  </button>
                </div>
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
                <span>Alle als ZIP sichern</span>
              </a>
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
                    const text = await file.text();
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
                  <span>Markdown (.md)</span>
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
                Oder Markdown-Liste einfügen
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
      </div>
    </div>
  );
}
