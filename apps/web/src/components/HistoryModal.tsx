import React, { useEffect, useMemo, useState } from 'react';
import type { MindmapDocument } from '@mindmap/core';
import {
  getHistoryVersion,
  listMapHistory,
  restoreHistoryVersion,
  type HistoryVersionInfo,
} from '../api/client';
import { formatDateTime } from '../utils/format';
import { IconClose, IconHistory, IconRestore } from './Icons';

interface HistoryModalProps {
  open: boolean;
  mapId: string;
  mapTitle: string;
  onRestored: (doc: MindmapDocument) => void;
  onClose: () => void;
}

function TreePreview({ doc }: { doc: MindmapDocument }): React.ReactElement {
  const items = useMemo(() => {
    const out: Array<{ id: string; text: string; depth: number; checked?: boolean }> = [];
    const visited = new Set<string>();
    const walk = (id: string, depth: number) => {
      if (visited.has(id) || out.length >= 60) return;
      visited.add(id);
      const node = doc.nodes[id];
      if (!node) return;
      out.push({
        id,
        text: node.text || 'Leerer Knoten',
        depth,
        checked: node.task ? node.task.checked : undefined,
      });
      for (const cid of node.childIds) {
        walk(cid, depth + 1);
      }
    };
    walk(doc.rootId, 0);
    return out;
  }, [doc]);

  const totalNodes = Object.keys(doc.nodes).length;

  return (
    <div className="mm-history-tree">
      {items.map((item) => (
        <div
          key={item.id}
          className={`mm-history-tree-row${item.depth === 0 ? ' is-root' : ''}`}
          style={{ paddingLeft: `${Math.min(item.depth, 5) * 14}px` }}
        >
          <span className="mm-history-tree-bullet" aria-hidden="true">
            {item.checked === true ? '✓' : item.checked === false ? '○' : '·'}
          </span>
          <span className="mm-history-tree-text">{item.text}</span>
        </div>
      ))}
      {totalNodes > items.length && (
        <div className="mm-history-tree-more">
          … und {totalNodes - items.length} weitere Knoten
        </div>
      )}
    </div>
  );
}

export function HistoryModal({
  open,
  mapId,
  mapTitle,
  onRestored,
  onClose,
}: HistoryModalProps): React.ReactElement | null {
  const [versions, setVersions] = useState<HistoryVersionInfo[]>([]);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [previewDoc, setPreviewDoc] = useState<MindmapDocument | null>(null);
  const [loadingList, setLoadingList] = useState(false);
  const [loadingPreview, setLoadingPreview] = useState(false);
  const [restoring, setRestoring] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!open) return;
    let cancelled = false;
    setLoadingList(true);
    setVersions([]);
    setSelectedId(null);
    setPreviewDoc(null);
    setError(null);

    void listMapHistory(mapId)
      .then((list) => {
        if (cancelled) return;
        setVersions(list);
        if (list.length > 0) {
          setSelectedId(list[0]!.versionId);
        }
      })
      .catch(() => {
        if (!cancelled) {
          setError('Verlauf konnte nicht geladen werden.');
        }
      })
      .finally(() => {
        if (!cancelled) setLoadingList(false);
      });

    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => {
      cancelled = true;
      window.removeEventListener('keydown', onKeyDown);
    };
  }, [open, mapId, onClose]);

  useEffect(() => {
    if (!open || !selectedId) {
      setPreviewDoc(null);
      return;
    }
    let cancelled = false;
    setLoadingPreview(true);
    void getHistoryVersion(mapId, selectedId)
      .then((doc) => {
        if (!cancelled) setPreviewDoc(doc);
      })
      .catch(() => {
        if (!cancelled) setPreviewDoc(null);
      })
      .finally(() => {
        if (!cancelled) setLoadingPreview(false);
      });
    return () => {
      cancelled = true;
    };
  }, [open, mapId, selectedId]);

  if (!open) return null;

  const selectedVersion = versions.find((v) => v.versionId === selectedId) ?? null;

  const handleRestore = async () => {
    if (!selectedId) return;
    setRestoring(true);
    setError(null);
    try {
      const restored = await restoreHistoryVersion(mapId, selectedId);
      onRestored(restored);
      onClose();
    } catch (err) {
      setError(
        err instanceof Error ? err.message : 'Wiederherstellen fehlgeschlagen.',
      );
    } finally {
      setRestoring(false);
    }
  };

  return (
    <div
      className="mm-scrim"
      role="presentation"
      onClick={(e) => {
        if (e.target === e.currentTarget && !restoring) onClose();
      }}
    >
      <div
        className="mm-history-modal mm-glass--sheet"
        role="dialog"
        aria-modal="true"
        aria-labelledby="mm-history-title"
      >
        <div className="mm-shortcuts-header">
          <h2 id="mm-history-title" className="mm-dialog-title">
            Ältere Stände · {mapTitle}
          </h2>
          <button
            type="button"
            className="mm-icon-btn"
            onClick={onClose}
            disabled={restoring}
            aria-label="Schließen"
          >
            <IconClose size={18} />
          </button>
        </div>

        {error && (
          <div className="mm-conflict-error" role="alert">
            {error}
          </div>
        )}

        {loadingList ? (
          <div className="mm-modal-empty">Lade Verlauf…</div>
        ) : versions.length === 0 ? (
          <div className="mm-modal-empty">
            Noch keine älteren Stände vorhanden. Sobald du Änderungen speicherst, werden bis zu 20 Stände automatisch gesichert.
          </div>
        ) : (
          <div className="mm-history-layout">
            <div className="mm-history-list" role="listbox" aria-label="Gespeicherte Stände">
              {versions.map((ver) => (
                <button
                  key={ver.versionId}
                  type="button"
                  role="option"
                  aria-selected={selectedId === ver.versionId}
                  className={`mm-history-item${selectedId === ver.versionId ? ' is-active' : ''}`}
                  onClick={() => setSelectedId(ver.versionId)}
                >
                  <div className="mm-history-item-top">
                    <IconHistory size={14} />
                    <span className="mm-history-rev">Stand #{ver.revision}</span>
                  </div>
                  <div className="mm-history-meta">
                    {formatDateTime(ver.savedAt)} · {ver.nodeCount} Knoten
                  </div>
                </button>
              ))}
            </div>

            <div className="mm-history-preview-pane">
              <div className="mm-history-preview-head">
                <span className="mm-sheet-label">
                  {selectedVersion
                    ? `Vorschau · Stand #${selectedVersion.revision}`
                    : 'Vorschau'}
                </span>
              </div>
              {loadingPreview ? (
                <div className="mm-modal-empty">Lade Vorschau…</div>
              ) : previewDoc ? (
                <TreePreview doc={previewDoc} />
              ) : (
                <div className="mm-modal-empty">Wähle einen Stand aus.</div>
              )}
            </div>
          </div>
        )}

        <div className="mm-dialog-actions">
          <button
            type="button"
            className="mm-btn mm-btn--tonal"
            onClick={onClose}
            disabled={restoring}
          >
            Schließen
          </button>
          {versions.length > 0 && (
            <button
              type="button"
              className="mm-btn mm-btn--primary"
              disabled={!selectedId || restoring}
              onClick={() => void handleRestore()}
            >
              <IconRestore size={16} />
              <span>
                {restoring ? 'Stelle wieder her…' : 'Diesen Stand wiederherstellen'}
              </span>
            </button>
          )}
        </div>
      </div>
    </div>
  );
}
