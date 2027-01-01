import React, { useLayoutEffect, useRef } from 'react';
import type { NoteDraft } from '../state/useQuickNotes';
import { DialogShell } from './DialogShell';
import { IconTrash } from './Icons';
import { isComposing } from '../utils/isComposing';
import { hasMod } from '../utils/shortcutKeys';

interface QuickNotesDialogProps {
  /** The newest first. */
  notes: NoteDraft[];
  onWrite: (id: string, text: string) => void;
  onRemove: (id: string) => void;
  onAdd: () => void;
  onClose: () => void;
}

/** Notes that could not be sent yet. Every letter is stored at once, so closing never loses anything. */
export function QuickNotesDialog({
  notes,
  onWrite,
  onRemove,
  onAdd,
  onClose,
}: QuickNotesDialogProps): React.ReactElement {
  const firstRef = useRef<HTMLTextAreaElement>(null);
  const newestId = notes[0]?.id;
  const unsecured = notes.some((note) => !note.stored);

  useLayoutEffect(() => {
    const field = firstRef.current;
    if (!field) return;
    field.focus({ preventScroll: true });
    field.setSelectionRange(field.value.length, field.value.length);
  }, [newestId]);

  return (
    <DialogShell
      className="mm-dialog mm-quick-notes"
      labelledBy="mm-quick-notes-title"
      initialFocus={firstRef}
      closeOnScrim={false}
      onClose={onClose}
    >
      <h2 id="mm-quick-notes-title" className="mm-dialog-title">
        Schnellnotiz
      </h2>
      <p className="mm-dialog-desc" role={unsecured ? 'alert' : undefined}>
        {unsecured
          ? 'Nicht gesichert. Speicher voll. Lass die App offen, bis die Notizen übertragen sind.'
          : 'Der Server ist nicht erreichbar. Deine Notizen sind auf diesem Gerät gesichert und werden später übertragen.'}
      </p>
      <ul className="mm-quick-notes-list">
        {notes.map((note, i) => (
          <li key={note.id} className="mm-quick-notes-row">
            <textarea
              ref={i === 0 ? firstRef : undefined}
              className="mm-input mm-quick-notes-field"
              rows={2}
              value={note.text}
              placeholder="Neue Notiz"
              aria-label={i === 0 ? 'Notiz' : `Wartende Notiz ${i}`}
              onChange={(e) => onWrite(note.id, e.target.value)}
              onKeyDown={(e) => {
                if (!isComposing(e) && e.key === 'Enter' && hasMod(e)) onClose();
              }}
            />
            <button
              type="button"
              className="mm-icon-btn"
              aria-label="Notiz löschen"
              onClick={() => onRemove(note.id)}
            >
              <IconTrash size={18} />
            </button>
          </li>
        ))}
      </ul>
      <div className="mm-dialog-actions">
        <button type="button" className="mm-btn mm-btn--tonal" onClick={onAdd}>
          Weitere Notiz
        </button>
        <button type="button" className="mm-btn mm-btn--primary" onClick={onClose}>
          Fertig
        </button>
      </div>
    </DialogShell>
  );
}
