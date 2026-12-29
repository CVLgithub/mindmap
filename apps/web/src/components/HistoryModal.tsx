import React, { useEffect, useMemo, useState } from 'react';
import type { MindmapDocument } from '@mindmap/core';
import {
  getHistoryVersion,
  listMapHistory,
  type HistoryVersionInfo,
} from '../api/client';
import { formatDateTime } from '../utils/format';
import { DialogShell } from './DialogShell';
import { IconClose, IconHistory, IconRestore } from './Icons';

interface HistoryModalProps {
  open: boolean;
  mapId: string;
  mapTitle: string;
  /** Changes of this map cannot reach the server right now. */
  unsent: boolean;
  /** Returns false if something unsent could not be saved first. */
  onRestore: (version: MindmapDocument) => Promise<boolean>;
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
  unsent,
  onRestore,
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
    return () => {
      cancelled = true;
    };
  }, [open, mapId]);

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
    if (!previewDoc) return;
    setRestoring(true);
    const restored = await onRestore(previewDoc);
    setRestoring(false);
    if (restored) onClose();
  };

  return (
    <DialogShell
      className="mm-history-modal"
      labelledBy="mm-history-title"
      onClose={onClose}
      canClose={!restoring}
    >
      <div className="mm-shortcuts-header">
        <h2 id="mm-history-title" className="mm-dialog-title">
          Verlauf · {mapTitle}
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

      <div className="mm-dialog-actions mm-history-actions">
        {unsent && versions.length > 0 && (
          <span className="mm-history-hint" role="status">
            Erst möglich, wenn alles übertragen ist.
          </span>
        )}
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
            disabled={!previewDoc || loadingPreview || restoring || unsent}
            onClick={() => void handleRestore()}
          >
            <IconRestore size={16} />
            <span>
              {restoring ? 'Stelle wieder her…' : 'Diesen Stand wiederherstellen'}
            </span>
          </button>
        )}
      </div>
    </DialogShell>
  );
}
