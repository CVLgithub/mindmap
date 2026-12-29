import React from 'react';
import { DialogShell } from './DialogShell';

interface SheetProps {
  /** Shown at the top with „Fertig“. Without it the sheet starts with its content. */
  title?: string;
  label: string;
  initialFocus?: React.RefObject<HTMLElement>;
  onClose: () => void;
  children: React.ReactNode;
}

/** Sheet from the lower edge, above the keyboard (DESIGN.md §5.2). */
export function Sheet({
  title,
  label,
  initialFocus,
  onClose,
  children,
}: SheetProps): React.ReactElement {
  return (
    <DialogShell
      className="mm-sheet"
      label={label}
      scrimClassName="mm-scrim--sheet"
      initialFocus={initialFocus}
      onClose={onClose}
    >
      <div className="mm-sheet-handle" aria-hidden="true" />
      {title !== undefined && (
        <div className="mm-sheet-head">
          <h2 className="mm-dialog-title">{title}</h2>
          <button type="button" className="mm-sheet-done" onClick={onClose}>
            Fertig
          </button>
        </div>
      )}
      {children}
    </DialogShell>
  );
}
