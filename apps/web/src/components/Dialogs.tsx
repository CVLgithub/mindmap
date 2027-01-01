import React, { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { MAX_CROSS_LINK_LABEL, crossLinkLabelAfterEdit } from '@mindmap/core';
import { DialogShell } from './DialogShell';
import { IconClose, IconSearch, IconTrash } from './Icons';
import { isComposing } from '../utils/isComposing';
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

  if (!open) return null;

  return (
    <DialogShell
      className="mm-dialog"
      role="alertdialog"
      labelledBy="mm-confirm-title"
      describedBy="mm-confirm-desc"
      initialFocus={cancelRef} // so that Enter never deletes (DESIGN.md §8.3)
      onClose={onCancel}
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
    </DialogShell>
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
  const shift = mac ? '⇧' : 'Umschalt';
  const enter = mac ? '↵' : 'Enter';

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === '?') onClose();
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  const leftCol: Array<{ label: string; keys: string[] }> = [
    { label: 'Kind anlegen, auch im Editor', keys: ['Tab'] },
    { label: 'Daneben anlegen, darunter', keys: [enter] },
    { label: 'Daneben anlegen, darüber', keys: [shift, enter] },
    { label: 'Bearbeiten', keys: ['Leertaste oder F2'] },
    { label: 'Text ersetzen', keys: ['Einfach lostippen'] },
    { label: 'Übernehmen / Abwählen', keys: ['Esc'] },
    { label: 'Zeilenumbruch im Editor', keys: [shift, enter] },
    { label: 'Ansicht verschieben', keys: ['Leertaste', 'Ziehen'] },
    { label: 'Navigieren', keys: ['←', '→', '↑', '↓'] },
    { label: 'Einrücken / Ausrücken (Gliederung)', keys: ['Tab', `${shift}+Tab`] },
    { label: 'Reihenfolge ändern', keys: [alt, '↑ / ↓'] },
    { label: 'Frei verschieben', keys: ['Ziehen'] },
    { label: 'Ohne Unterknoten verschieben', keys: [alt, 'Ziehen'] },
    { label: 'Erledigt umschalten', keys: [mod, enter] },
    { label: 'Einklappen / Ausklappen', keys: [mod, '← / →'] },
    { label: 'Bereich wechseln', keys: ['F6', `${shift}+F6`] },
  ];

  const rightCol: Array<{ label: string; keys: string[] }> = [
    { label: 'Farbe setzen / keine Farbe', keys: ['1 – 8', '0'] },
    { label: 'Querverbindung anlegen', keys: [mod, 'L'] },
    { label: 'Automatisch anordnen', keys: mac ? ['⇧', '⌘', 'L'] : ['Strg', 'Umschalt', 'L'] },
    { label: 'Knoten löschen', keys: [mac ? '⌫ / Entf' : 'Entf / Rück'] },
    { label: 'Rückgängig', keys: [mod, 'Z'] },
    { label: 'Wiederholen', keys: mac ? ['⇧', '⌘', 'Z'] : ['Strg', 'Y'] },
    { label: 'Zoomen / 100 %', keys: [mod, '+ / − / 0'] },
    { label: 'Einpassen', keys: [shift, '1'] },
    { label: 'In dieser Mindmap suchen', keys: [mod, 'F'] },
    { label: 'In allen Mindmaps suchen', keys: [mod, 'K'] },
    { label: 'Seitenleiste / Details', keys: [alt, mod, 'S / I'] },
    { label: 'Neue Mindmap', keys: [alt, mod, 'N'] },
    { label: 'Neue Schnellnotiz', keys: [shift, alt, mod, 'N'] },
    { label: 'Text oder Bild einfügen', keys: [mod, 'V'] },
    { label: 'Tastenkürzel', keys: ['?'] },
  ];

  return (
    <DialogShell
      className="mm-shortcuts-dialog"
      labelledBy="mm-shortcuts-title"
      onClose={onClose}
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
    </DialogShell>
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

  useLayoutEffect(() => {
    if (!open) return;
    setLabel(initialLabel);
    inputRef.current?.select();
  }, [open, initialLabel]);

  if (!open) return null;

  const commitIfChanged = () => {
    const next = crossLinkLabelAfterEdit(label, initialLabel);
    if (next !== initialLabel) onSave(next);
    else onClose();
  };

  return (
    <DialogShell
      className="mm-dialog"
      labelledBy="mm-link-title"
      initialFocus={inputRef}
      onClose={commitIfChanged}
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
          commitIfChanged();
        }}
      >
        <input
          ref={inputRef}
          type="text"
          className="mm-input"
          maxLength={Math.max(MAX_CROSS_LINK_LABEL, initialLabel.length)}
          value={label}
          onChange={(e) => setLabel(e.target.value)}
          onKeyDown={(e) => {
            if (!isComposing(e) && e.key === 'Escape') {
              e.preventDefault();
              e.stopPropagation();
              commitIfChanged();
            }
          }}
          placeholder={`Beschriftung (optional, max. ${MAX_CROSS_LINK_LABEL} Zeichen)`}
          aria-label="Beschriftung der Querverbindung"
        />
        <div className="mm-dialog-actions mm-dialog-actions--split">
          <button
            type="button"
            className="mm-btn mm-btn--danger-ghost"
            onClick={onDelete}
          >
            <IconTrash size={16} />
            <span>Entfernen</span>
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
    </DialogShell>
  );
}

/* ================= Rename a map from the list ================= */
interface RenameDialogProps {
  title: string;
  onSave: (title: string) => void;
  onClose: () => void;
}

export function RenameDialog({ title, onSave, onClose }: RenameDialogProps): React.ReactElement {
  const [value, setValue] = useState(title);
  const inputRef = useRef<HTMLInputElement | null>(null);
  useLayoutEffect(() => inputRef.current?.select(), []);

  return (
    <DialogShell
      className="mm-dialog"
      labelledBy="mm-rename-title"
      initialFocus={inputRef}
      onClose={() => {
        const trimmed = value.trim();
        if (trimmed && trimmed !== title) onSave(trimmed);
        else onClose();
      }}
    >
      <h2 id="mm-rename-title" className="mm-dialog-title">
        Mindmap umbenennen
      </h2>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          if (value.trim()) onSave(value.trim());
        }}
      >
        <input
          ref={inputRef}
          type="text"
          className="mm-input"
          value={value}
          onChange={(e) => setValue(e.target.value)}
          aria-label="Titel"
        />
        <div className="mm-dialog-actions">
          <button type="button" className="mm-btn mm-btn--tonal" onClick={onClose}>
            Abbrechen
          </button>
          <button
            type="submit"
            className="mm-btn mm-btn--primary"
            aria-disabled={value.trim() === '' || undefined}
          >
            Umbenennen
          </button>
        </div>
      </form>
    </DialogShell>
  );
}

/* ================= Canvas Search Overlay (⌘F) ================= */
interface CanvasSearchBarProps {
  open: boolean;
  /** Counts up whenever somebody wants to search, also while the bar is open already. */
  request: number;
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
  request,
  query,
  matchCount,
  activeIndex,
  onChange,
  onPrev,
  onNext,
  onClose,
}: CanvasSearchBarProps): React.ReactElement | null {
  const inputRef = useRef<HTMLInputElement | null>(null);

  // A layout effect, so that the very next letter lands here. On the map it would replace the selected node
  useLayoutEffect(() => {
    inputRef.current?.focus();
    inputRef.current?.select();
  }, [open, request]);

  if (!open) return null;

  return (
    <div className="mm-canvas-search mm-menu-surface" role="search">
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
          if (isComposing(e)) return;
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
