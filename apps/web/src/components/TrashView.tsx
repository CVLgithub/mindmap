import React, { useState } from 'react';
import type { TrashItem } from '../api/client';
import { formatTrashRetention } from '../utils/format';
import { ConfirmDialog } from './Dialogs';
import { IconChevronLeft, IconRestore, IconTrash } from './Icons';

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
              Gelöschte Mindmaps bleiben hier 30 Tage gespeichert.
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
                  <div className="mm-trash-row-info">
                    <div className="mm-list-row-title">{item.title}</div>
                    <div className="mm-list-row-meta">
                      {formatTrashRetention(item.deletedAt)} · {item.nodeCount} Knoten
                    </div>
                  </div>
                  <div className="mm-trash-row-buttons">
                    <button
                      type="button"
                      className="mm-btn mm-btn--tonal mm-btn--sm"
                      disabled={busyId === item.id}
                      onClick={async () => {
                        setBusyId(item.id);
                        try {
                          await onRestore(item);
                        } finally {
                          setBusyId(null);
                        }
                      }}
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

      <ConfirmDialog
        open={confirmItem !== null}
        title="Endgültig löschen?"
        description={
          confirmItem
            ? `„${confirmItem.title}“ und alle ${confirmItem.nodeCount} Knoten werden entfernt. Das lässt sich nicht rückgängig machen.`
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
