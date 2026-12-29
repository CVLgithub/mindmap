import React, { useEffect, useState } from 'react';
import type { SaveStatus } from '../state/mapSaver';
import { useDecisionDialog } from './useDecisionDialog';

export type SaveProblem = Extract<SaveStatus, 'deleted' | 'failed' | 'unsecured'>;

interface SaveProblemDialogProps {
  /** null: closed */
  problem: SaveProblem | null;
  /** HTTP status of a rejected save */
  rejectedWith: number | null;
  onSaveAsNew: () => Promise<void>;
  onSaveAsFile: () => void;
  onDiscard: () => void;
  onLater: () => void;
}

const TITLE: Record<SaveProblem, string> = {
  deleted: 'Mindmap gelöscht',
  failed: 'Nicht gespeichert',
  unsecured: 'Nicht gesichert',
};

/** Ways out if changes cannot reach the server (DESIGN.md §8.1). */
export function SaveProblemDialog({
  problem,
  rejectedWith,
  onSaveAsNew,
  onSaveAsFile,
  onDiscard,
  onLater,
}: SaveProblemDialogProps): React.ReactElement | null {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    setBusy(false);
    setError(null);
  }, [problem]);

  const saveAsNew = () => {
    setBusy(true);
    setError(null);
    onSaveAsNew()
      .catch(() => setError('Das hat nicht geklappt. Bitte prüfe die Verbindung.'))
      .finally(() => setBusy(false));
  };

  const primary =
    problem === 'deleted'
      ? { label: 'Als neue Mindmap speichern', run: saveAsNew }
      : { label: 'Als Datei sichern', run: onSaveAsFile };

  const { dialogRef, onClickCapture } = useDecisionDialog(problem !== null, {
    onEnter: () => !busy && primary.run(),
    onEscape: () => !busy && onLater(),
  });

  if (!problem) return null;

  const description = {
    deleted: 'Diese Mindmap wurde gelöscht. Deine letzten Änderungen sind noch hier.',
    failed:
      rejectedWith === 413
        ? 'Die Mindmap ist zu groß für den Server. Verkleinere sie oder sichere sie als Datei.'
        : `Der Server nimmt diese Fassung nicht an (Fehler ${rejectedWith ?? 400}). Mach die letzte Änderung rückgängig oder sichere die Mindmap als Datei.`,
    unsecured:
      'Der Speicher dieses Browsers ist voll und der Server gerade nicht erreichbar. Lass die Seite offen, bis die Verbindung zurück ist, oder sichere die Mindmap als Datei.',
  }[problem];

  return (
    <div className="mm-scrim" role="presentation" onClickCapture={onClickCapture}>
      <div
        ref={dialogRef}
        tabIndex={-1}
        className="mm-dialog mm-dialog--decision mm-glass--sheet"
        role="alertdialog"
        aria-modal="true"
        aria-labelledby="mm-save-problem-title"
        aria-describedby="mm-save-problem-desc"
      >
        <h2 id="mm-save-problem-title" className="mm-dialog-title">
          {TITLE[problem]}
        </h2>
        <p id="mm-save-problem-desc" className="mm-dialog-desc">
          {description}
        </p>
        {error && (
          <div className="mm-conflict-error" role="alert">
            {error}
          </div>
        )}
        <div className="mm-conflict-footer">
          <button type="button" className="mm-btn mm-btn--ghost" onClick={onLater} disabled={busy}>
            Später
          </button>
          <div className="mm-conflict-actions">
            {problem === 'deleted' && (
              <button
                type="button"
                className="mm-btn mm-btn--tonal"
                onClick={onDiscard}
                disabled={busy}
              >
                Verwerfen
              </button>
            )}
            <button
              type="button"
              className="mm-btn mm-btn--primary"
              onClick={primary.run}
              disabled={busy}
            >
              {busy ? 'Speichere…' : primary.label}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
