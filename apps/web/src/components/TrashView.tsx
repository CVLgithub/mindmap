import React, { useEffect, useState } from 'react';
import type { MindmapDocument } from '@mindmap/core';
import { getTrashedMap, type TrashItem } from '../api/client';
import { errorText } from '../utils/errorText';
import { formatShortDate } from '../utils/format';
import { ConfirmDialog } from './Dialogs';
import { DialogShell } from './DialogShell';
import { IconChevronLeft, IconClose, IconRestore, IconTrash } from './Icons';
import { TreePreview } from './TreePreview';

interface TrashViewProps {
  items: TrashItem[];
  loading: boolean;
  failed: boolean;
  onRetry: () => void;
  onBack: () => void;
  onRestore: (item: TrashItem) => Promise<void>;
  onDeletePermanent: (item: TrashItem) => Promise<void>;
  onEmptyTrash: () => Promise<void>;
}

export function TrashView({
  items,
  loading,
  failed,
  onRetry,
  onBack,
  onRestore,
  onDeletePermanent,
  onEmptyTrash,
}: TrashViewProps): React.ReactElement {
  const [confirmItem, setConfirmItem] = useState<TrashItem | null>(null);
  const [confirmEmpty, setConfirmEmpty] = useState(false);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [previewItem, setPreviewItem] = useState<TrashItem | null>(null);

  const restore = async (item: TrashItem) => {
    setBusyId(item.id);
    try {
      await onRestore(item);
    } finally {
      setBusyId(null);
    }
  };

  return (
    <div className="mm-chrome-page">
      <div className="mm-chrome-fade" aria-hidden="true" />
      <div className="mm-chrome-container">
        <header className="mm-trash-header">
          <button
            type="button"
            className="mm-circle-btn mm-glass"
            onClick={onBack}
            aria-label="Zurück zur Übersicht"
          >
            <IconChevronLeft size={20} />
          </button>
          <h1 className="mm-page-title">Papierkorb</h1>
          {items.length > 0 && (
            <button
              type="button"
              className="mm-btn mm-btn--danger-ghost mm-trash-empty-desktop"
              onClick={() => setConfirmEmpty(true)}
            >
              <IconTrash size={16} />
              <span>Papierkorb leeren</span>
            </button>
          )}
        </header>

        {loading && items.length === 0 ? (
          <div className="mm-empty-state">
            <p className="mm-empty-desc">Lade Papierkorb…</p>
          </div>
        ) : failed && items.length === 0 ? (
          <div className="mm-empty-state">
            <p className="mm-empty-title">Papierkorb konnte nicht geladen werden</p>
            <button type="button" className="mm-btn mm-btn--tonal" onClick={onRetry}>
              Erneut versuchen
            </button>
          </div>
        ) : items.length === 0 ? (
          <div className="mm-empty-state">
            <p className="mm-empty-title">Papierkorb ist leer</p>
            <p className="mm-empty-desc">
              Gelöschte Mindmaps bleiben hier, bis du sie endgültig löschst.
            </p>
          </div>
        ) : (
          <section className="mm-list-section" aria-label="Gelöschte Mindmaps">
            <div className="mm-list-group">
              {items.map((item, idx) => (
                <div
                  key={item.id}
                  className={`mm-trash-row${idx === items.length - 1 ? ' mm-list-row--last' : ''}`}
                >
                  <button
                    type="button"
                    className="mm-trash-row-info"
                    aria-label={`${item.title} ansehen`}
                    onClick={() => setPreviewItem(item)}
                  >
                    <span className="mm-list-row-title">{item.title}</span>
                    <span className="mm-list-row-meta">
                      Gelöscht am {formatShortDate(item.deletedAt)} · {item.nodeCount} Knoten
                    </span>
                  </button>
                  <div className="mm-trash-row-buttons">
                    <button
                      type="button"
                      className="mm-btn mm-btn--tonal mm-btn--sm"
                      disabled={busyId === item.id}
                      onClick={() => void restore(item)}
                    >
                      <IconRestore size={15} />
                      <span>Wiederherstellen</span>
                    </button>
                    <button
                      type="button"
                      className="mm-btn mm-btn--danger-ghost mm-btn--sm"
                      disabled={busyId === item.id}
                      onClick={() => setConfirmItem(item)}
                      aria-label={`${item.title} endgültig löschen`}
                    >
                      <IconTrash size={15} />
                      <span>Endgültig löschen</span>
                    </button>
                  </div>
                </div>
              ))}
            </div>
          </section>
        )}
      </div>

      {items.length > 0 && (
        <div className="mm-home-bottom-bar mm-glass mm-trash-bottom-bar">
          <button
            type="button"
            className="mm-home-cta mm-home-cta--secondary mm-trash-empty-cta"
            onClick={() => setConfirmEmpty(true)}
          >
            <IconTrash size={18} className="mm-icon-danger" />
            <span>Papierkorb leeren</span>
          </button>
        </div>
      )}

      {previewItem && (
        <TrashPreview
          item={previewItem}
          onClose={() => setPreviewItem(null)}
          onRestore={() => {
            setPreviewItem(null);
            void restore(previewItem);
          }}
          onDelete={() => {
            setPreviewItem(null);
            setConfirmItem(previewItem);
          }}
        />
      )}

      <ConfirmDialog
        open={confirmItem !== null}
        title="Endgültig löschen?"
        description={
          confirmItem
            ? confirmItem.nodeCount <= 1
              ? `„${confirmItem.title}“ wird endgültig entfernt. Das lässt sich nicht rückgängig machen.`
              : `„${confirmItem.title}“ und alle ${confirmItem.nodeCount} Knoten werden entfernt. Das lässt sich nicht rückgängig machen.`
            : ''
        }
        confirmLabel="Löschen"
        onCancel={() => setConfirmItem(null)}
        onConfirm={async () => {
          const target = confirmItem;
          setConfirmItem(null);
          if (target) {
            await onDeletePermanent(target);
          }
        }}
      />

      <ConfirmDialog
        open={confirmEmpty}
        title="Papierkorb leeren?"
        description={`${items.length} ${items.length === 1 ? 'Mindmap wird' : 'Mindmaps werden'} endgültig entfernt. Das lässt sich nicht rückgängig machen.`}
        confirmLabel="Leeren"
        onCancel={() => setConfirmEmpty(false)}
        onConfirm={async () => {
          setConfirmEmpty(false);
          await onEmptyTrash();
        }}
      />
    </div>
  );
}

interface TrashPreviewProps {
  item: TrashItem;
  onClose: () => void;
  onRestore: () => void;
  onDelete: () => void;
}

/** What is in a deleted map, to look at before deciding. */
function TrashPreview({
  item,
  onClose,
  onRestore,
  onDelete,
}: TrashPreviewProps): React.ReactElement {
  const [doc, setDoc] = useState<MindmapDocument | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    let isActive = true;
    setError(null);
    getTrashedMap(item.id).then(
      (map) => isActive && setDoc(map),
      (err) => isActive && setError(errorText(err, 'Mindmap konnte nicht geladen werden.')),
    );
    return () => {
      isActive = false;
    };
  }, [attempt, item.id]);

  return (
    <DialogShell className="mm-modal-lg" labelledBy="mm-trash-preview-title" onClose={onClose}>
      <div className="mm-shortcuts-header">
        <h2 id="mm-trash-preview-title" className="mm-dialog-title">
          {item.title}
        </h2>
        <button type="button" className="mm-icon-btn" onClick={onClose} aria-label="Schließen">
          <IconClose size={18} />
        </button>
      </div>
      <div className="mm-trash-preview">
        {doc ? (
          <TreePreview doc={doc} />
        ) : error ? (
          <div className="mm-modal-empty" role="alert">
            <p>{error}</p>
            <button
              type="button"
              className="mm-btn mm-btn--tonal"
              onClick={() => setAttempt((n) => n + 1)}
            >
              Erneut versuchen
            </button>
          </div>
        ) : (
          <div className="mm-modal-empty">Lade Vorschau…</div>
        )}
      </div>
      <div className="mm-dialog-actions">
        <button
          type="button"
          className="mm-btn mm-btn--danger-ghost"
          aria-label="Endgültig löschen"
          onClick={onDelete}
        >
          Löschen
        </button>
        <button type="button" className="mm-btn mm-btn--primary" onClick={onRestore}>
          Wiederherstellen
        </button>
      </div>
    </DialogShell>
  );
}
