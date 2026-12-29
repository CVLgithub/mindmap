import React, { useEffect, useRef, useState } from 'react';
import { IconClose, IconSearch, IconTrash } from './Icons';
import { isMacPlatform } from '../utils/format';

/* ================= Confirm Delete Dialog ================= */
export interface ConfirmDialogProps {
  open: boolean;
  title: string;
  description: string;
  confirmLabel: string;
  cancelLabel?: string;
  danger?: boolean;
  onConfirm: () => void;
  onCancel: () => void;
}

export function ConfirmDialog({
  open,
  title,
  description,
  confirmLabel,
  cancelLabel = 'Abbrechen',
  danger = true,
  onConfirm,
  onCancel,
}: ConfirmDialogProps): React.ReactElement | null {
  const cancelRef = useRef<HTMLButtonElement | null>(null);

  useEffect(() => {
    if (!open) return;
    // Focus MUST be on Cancel so Enter never triggers permanent deletion (DESIGN.md §8.3)
    const timer = window.setTimeout(() => {
      cancelRef.current?.focus();
    }, 10);
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onCancel();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => {
      window.clearTimeout(timer);
      window.removeEventListener('keydown', onKeyDown);
    };
  }, [open, onCancel]);

  if (!open) return null;

  return (
    <div
      className="mm-scrim"
      role="presentation"
      onClick={(e) => {
        if (e.target === e.currentTarget) onCancel();
      }}
    >
      <div
        className="mm-dialog mm-glass--sheet"
        role="alertdialog"
        aria-modal="true"
        aria-labelledby="mm-confirm-title"
        aria-describedby="mm-confirm-desc"
      >
        <h2 id="mm-confirm-title" className="mm-dialog-title">
          {title}
        </h2>
        <p id="mm-confirm-desc" className="mm-dialog-desc">
          {description}
        </p>
        <div className="mm-dialog-actions">
          <button
            ref={cancelRef}
            type="button"
            className="mm-btn mm-btn--tonal"
            onClick={onCancel}
          >
            {cancelLabel}
          </button>
          <button
            type="button"
            className={`mm-btn ${danger ? 'mm-btn--danger' : 'mm-btn--primary'}`}
            onClick={onConfirm}
          >
            {confirmLabel}
          </button>
        </div>
      </div>
    </div>
  );
}

/* ================= Shortcuts Help Dialog (?) ================= */
interface ShortcutsDialogProps {
  open: boolean;
  onClose: () => void;
}

export function ShortcutsDialog({
  open,
  onClose,
}: ShortcutsDialogProps): React.ReactElement | null {
  const mac = isMacPlatform();
  const mod = mac ? '⌘' : 'Strg';
  const alt = mac ? '⌥' : 'Alt';

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape' || e.key === '?') {
        e.preventDefault();
        onClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  const leftCol: Array<{ label: string; keys: string[] }> = [
    { label: 'Kind anlegen', keys: ['Tab'] },
    { label: 'Geschwister danach', keys: ['↵'] },
    { label: 'Geschwister davor', keys: ['⇧', '↵'] },
    { label: 'Bearbeiten', keys: ['Leertaste'] },
    { label: 'Bearbeiten (alt.)', keys: ['F2'] },
    { label: 'Beenden / Abwählen', keys: ['Esc'] },
    { label: 'Zeilenumbruch im Editor', keys: ['⇧', '↵'] },
    { label: 'Navigieren', keys: ['←', '→', '↑', '↓'] },
    { label: 'Reihenfolge ändern', keys: [alt, '↑ / ↓'] },
    { label: 'Frei verschieben / ohne Kinder', keys: ['Ziehen /', alt] },
    { label: 'Erledigt umschalten', keys: [mod, '↵'] },
    { label: 'Einklappen / Ausklappen', keys: [mod, '← / →'] },
  ];

  const rightCol: Array<{ label: string; keys: string[] }> = [
    { label: 'Farbe setzen', keys: ['1 – 8'] },
    { label: 'Keine Farbe', keys: ['0'] },
    { label: 'Querverbindung', keys: [mod, 'L'] },
    { label: 'Automatisch anordnen', keys: ['⇧', mod, 'L'] },
    { label: 'Knoten löschen', keys: ['⌫ / Entf'] },
    { label: 'Rückgängig', keys: [mod, 'Z'] },
    { label: 'Wiederholen', keys: mac ? ['⇧', '⌘', 'Z'] : ['Strg', 'Y'] },
    { label: 'Zoomen / 100 %', keys: [mod, '+ / − / 0'] },
    { label: 'Einpassen', keys: ['⇧', '1'] },
    { label: 'Suchen', keys: [mod, 'F'] },
    { label: 'Seitenleiste / Inspektor', keys: [alt, mod, 'S / I'] },
    { label: 'Neue Mindmap', keys: [alt, mod, 'N'] },
    { label: 'Tastenkürzel', keys: ['?'] },
  ];

  return (
    <div
      className="mm-scrim"
      role="presentation"
      onClick={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="mm-shortcuts-dialog mm-glass--sheet"
        role="dialog"
        aria-modal="true"
        aria-labelledby="mm-shortcuts-title"
      >
        <div className="mm-shortcuts-header">
          <h2 id="mm-shortcuts-title" className="mm-dialog-title">
            Tastenkürzel
          </h2>
          <button
            type="button"
            className="mm-icon-btn"
            onClick={onClose}
            aria-label="Schließen"
          >
            <IconClose size={18} />
          </button>
        </div>
        <div className="mm-shortcuts-grid">
          <div className="mm-shortcuts-col">
            {leftCol.map((item) => (
              <div key={item.label} className="mm-shortcut-row">
                <span className="mm-shortcut-label">{item.label}</span>
                <span className="mm-shortcut-keys">
                  {item.keys.map((k, idx) => (
                    <kbd key={idx} className="mm-kbd">
                      {k}
                    </kbd>
                  ))}
                </span>
              </div>
            ))}
          </div>
          <div className="mm-shortcuts-col">
            {rightCol.map((item) => (
              <div key={item.label} className="mm-shortcut-row">
                <span className="mm-shortcut-label">{item.label}</span>
                <span className="mm-shortcut-keys">
                  {item.keys.map((k, idx) => (
                    <kbd key={idx} className="mm-kbd">
                      {k}
                    </kbd>
                  ))}
                </span>
              </div>
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}

/* ================= CrossLink Edit Dialog ================= */
interface CrossLinkDialogProps {
  open: boolean;
  fromText: string;
  toText: string;
  initialLabel: string;
  onSave: (label: string) => void;
  onDelete: () => void;
  onClose: () => void;
}

export function CrossLinkDialog({
  open,
  fromText,
  toText,
  initialLabel,
  onSave,
  onDelete,
  onClose,
}: CrossLinkDialogProps): React.ReactElement | null {
  const [label, setLabel] = useState(initialLabel);
  const inputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (!open) return;
    setLabel(initialLabel);
    const t = window.setTimeout(() => {
      inputRef.current?.focus();
      inputRef.current?.select();
    }, 10);
    return () => window.clearTimeout(t);
  }, [open, initialLabel]);

  if (!open) return null;

  return (
    <div
      className="mm-scrim"
      role="presentation"
      onClick={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="mm-dialog mm-glass--sheet"
        role="dialog"
        aria-modal="true"
        aria-labelledby="mm-link-title"
      >
        <h2 id="mm-link-title" className="mm-dialog-title">
          Querverbindung
        </h2>
        <p className="mm-dialog-desc">
          {fromText || 'Knoten'} → {toText || 'Knoten'}
        </p>
        <form
          onSubmit={(e) => {
            e.preventDefault();
            onSave(label.trim().slice(0, 40));
          }}
        >
          <input
            ref={inputRef}
            type="text"
            className="mm-input"
            maxLength={40}
            value={label}
            onChange={(e) => setLabel(e.target.value)}
            placeholder="Beschriftung (optional, max. 40 Zeichen)"
            aria-label="Beschriftung der Querverbindung"
          />
          <div className="mm-dialog-actions mm-dialog-actions--split">
            <button
              type="button"
              className="mm-btn mm-btn--danger-ghost"
              onClick={onDelete}
            >
              <IconTrash size={16} />
              <span>Löschen</span>
            </button>
            <div className="mm-dialog-actions-right">
              <button type="button" className="mm-btn mm-btn--tonal" onClick={onClose}>
                Abbrechen
              </button>
              <button type="submit" className="mm-btn mm-btn--primary">
                Speichern
              </button>
            </div>
          </div>
        </form>
      </div>
    </div>
  );
}

/* ================= Canvas Search Overlay (⌘F) ================= */
interface CanvasSearchBarProps {
  open: boolean;
  query: string;
  matchCount: number;
  activeIndex: number;
  onChange: (q: string) => void;
  onPrev: () => void;
  onNext: () => void;
  onClose: () => void;
}

export function CanvasSearchBar({
  open,
  query,
  matchCount,
  activeIndex,
  onChange,
  onPrev,
  onNext,
  onClose,
}: CanvasSearchBarProps): React.ReactElement | null {
  const inputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (!open) return;
    const t = window.setTimeout(() => {
      inputRef.current?.focus();
      inputRef.current?.select();
    }, 10);
    return () => window.clearTimeout(t);
  }, [open]);

  if (!open) return null;

  return (
    <div className="mm-canvas-search mm-glass" role="search">
      <IconSearch size={16} className="mm-canvas-search-icon" />
      <input
        ref={inputRef}
        type="search"
        className="mm-canvas-search-input"
        value={query}
        onChange={(e) => onChange(e.target.value)}
        placeholder="In Mindmap suchen"
        aria-label="In Mindmap suchen"
        onKeyDown={(e) => {
          if (e.key === 'Escape') {
            e.preventDefault();
            onClose();
          } else if (e.key === 'Enter') {
            e.preventDefault();
            if (e.shiftKey) onPrev();
            else onNext();
          }
        }}
      />
      {query.trim().length > 0 && (
        <span className="mm-canvas-search-count">
          {matchCount === 0 ? '0' : `${activeIndex + 1}/${matchCount}`}
        </span>
      )}
      <button
        type="button"
        className="mm-icon-btn mm-icon-btn--sm"
        onClick={onPrev}
        disabled={matchCount === 0}
        aria-label="Vorheriger Treffer"
      >
        ↑
      </button>
      <button
        type="button"
        className="mm-icon-btn mm-icon-btn--sm"
        onClick={onNext}
        disabled={matchCount === 0}
        aria-label="Nächster Treffer"
      >
        ↓
      </button>
      <button
        type="button"
        className="mm-icon-btn mm-icon-btn--sm"
        onClick={onClose}
        aria-label="Suche schließen"
      >
        <IconClose size={16} />
      </button>
    </div>
  );
}
