import React, { useCallback, useEffect, useMemo, useState } from 'react';
import type { MindmapDocument } from '@mindmap/core';
import { getHistoryVersion, listMapHistory, type HistoryVersionInfo } from '../api/client';
import { missingNodes } from '../state/restoreBranch';
import { formatDateTime, formatDay, formatTime } from '../utils/format';
import { DialogShell } from './DialogShell';
import { IconClose, IconRestore } from './Icons';
import { TreePreview } from './TreePreview';

interface HistoryModalProps {
  /** The map as it is now. */
  doc: MindmapDocument;
  isMobile: boolean;
  /** Changes of this map cannot reach the server right now. */
  unsent: boolean;
  /** Returns false if something unsent could not be saved first. */
  onRestore: (version: MindmapDocument) => Promise<boolean>;
  onBringBack: (version: MindmapDocument, nodeId: string) => void;
  onClose: () => void;
}

function changesText({ removed, added, changed }: HistoryVersionInfo['changesAfter']): string | null {
  const parts = [
    { count: removed, what: 'entfernt' },
    { count: added, what: 'hinzugefügt' },
    { count: changed, what: 'geändert' },
  ].filter((part) => part.count > 0);
  if (parts.length === 0) return null;
  return `danach ${parts.map(({ count, what }, i) => `${count} ${i === 0 ? 'Knoten ' : ''}${what}`).join(', ')}`;
}

function byDay(versions: HistoryVersionInfo[]): Array<{ day: string; versions: HistoryVersionInfo[] }> {
  const days: Array<{ day: string; versions: HistoryVersionInfo[] }> = [];
  for (const version of versions) {
    const day = formatDay(version.savedAt);
    if (days[days.length - 1]?.day !== day) days.push({ day, versions: [] });
    days[days.length - 1]!.versions.push(version);
  }
  return days;
}

/** Older versions of a map (DESIGN.md §8.2a). Render it only while it is open. */
export function HistoryModal({
  doc,
  isMobile,
  unsent,
  onRestore,
  onBringBack,
  onClose,
}: HistoryModalProps): React.ReactElement {
  const mapId = doc.id;
  /** Null while loading. */
  const [versions, setVersions] = useState<HistoryVersionInfo[] | null>(null);
  const [selected, setSelected] = useState<HistoryVersionInfo | null>(null);
  const [preview, setPreview] = useState<{ versionId: string; doc: MindmapDocument } | null>(null);
  const [failed, setFailed] = useState<'list' | 'preview' | null>(null);
  const [restoring, setRestoring] = useState(false);

  const loadList = useCallback(async () => {
    setFailed(null);
    try {
      const list = await listMapHistory(mapId);
      setVersions(list);
      setSelected(list[0] ?? null);
    } catch {
      setFailed('list');
    }
  }, [mapId]);

  useEffect(() => {
    void loadList();
  }, [loadList]);

  const versionId = selected?.versionId;
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    if (!versionId) return;
    let cancelled = false;
    setFailed(null);
    getHistoryVersion(mapId, versionId).then(
      (loaded) => !cancelled && setPreview({ versionId, doc: loaded }),
      () => !cancelled && setFailed('preview'),
    );
    return () => {
      cancelled = true;
    };
  }, [attempt, mapId, versionId]);

  const shownDoc = preview?.versionId === versionId ? preview?.doc ?? null : null;

  const missing = useMemo(
    () => (shownDoc ? missingNodes(shownDoc, doc) : undefined),
    [doc, shownDoc],
  );

  const handleRestore = async () => {
    if (!shownDoc) return;
    setRestoring(true);
    const restored = await onRestore(shownDoc);
    setRestoring(false);
    if (restored) onClose();
  };

  const failure = (text: string, retry: () => void) => (
    <div className="mm-modal-empty" role="alert">
      <p>{text}</p>
      <button type="button" className="mm-btn mm-btn--tonal" onClick={retry}>
        Erneut versuchen
      </button>
    </div>
  );

  const list = versions && versions.length > 0 && (
    <div className="mm-history-list" role="listbox" aria-label="Gespeicherte Stände">
      {byDay(versions).map((group) => (
        <div key={group.day} role="group" aria-label={group.day} className="mm-history-day">
          <div className="mm-history-day-title" aria-hidden="true">
            {group.day}
          </div>
          {group.versions.map((ver) => {
            const changes = changesText(ver.changesAfter);
            return (
              <button
                key={ver.versionId}
                type="button"
                role="option"
                aria-selected={ver === selected}
                className={`mm-history-item${ver === selected ? ' is-active' : ''}`}
                onClick={() => setSelected(ver)}
              >
                <span className="mm-history-item-top">
                  <span className="mm-history-time">{formatTime(ver.savedAt)}</span>
                  <span className="mm-history-meta">{ver.nodeCount} Knoten</span>
                </span>
                {changes && <span className="mm-history-meta">{changes}</span>}
              </button>
            );
          })}
        </div>
      ))}
    </div>
  );

  return (
    <DialogShell
      className="mm-history-modal"
      labelledBy="mm-history-title"
      onClose={onClose}
      canClose={!restoring}
    >
      <div className="mm-shortcuts-header">
        <h2 id="mm-history-title" className="mm-dialog-title">
          Verlauf · {doc.title}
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

      {failed === 'list' ? (
        failure('Verlauf konnte nicht geladen werden.', () => void loadList())
      ) : versions === null ? (
        <div className="mm-modal-empty">Lade Verlauf…</div>
      ) : !list ? (
        <div className="mm-modal-empty">
          Noch keine älteren Stände. Der Server hebt sie beim Speichern von selbst auf: die neuesten
          und aus den letzten 30 Tagen mindestens einen je Tag, an dem du gearbeitet hast.
        </div>
      ) : (
        <div className="mm-history-layout">
          {list}
          <div className="mm-history-preview-pane">
            <div className="mm-history-preview-head">
              <span className="mm-sheet-label">
                {selected ? `Stand von ${formatDateTime(selected.savedAt)}` : ''}
              </span>
              {missing && missing.all.size > 0 && (
                <span className="mm-tree-legend">{missing.all.size} fehlen heute</span>
              )}
            </div>
            {failed === 'preview' ? (
              failure('Dieser Stand konnte nicht geladen werden.', () => setAttempt((n) => n + 1))
            ) : shownDoc ? (
              <TreePreview
                doc={shownDoc}
                missing={missing}
                onBringBack={(nodeId) => {
                  onBringBack(shownDoc, nodeId);
                  onClose();
                }}
              />
            ) : (
              <div className="mm-modal-empty">Lade Vorschau…</div>
            )}
          </div>
        </div>
      )}

      {(list || !isMobile) && (
        <div className="mm-dialog-actions mm-history-actions">
          {unsent && list && (
            <span className="mm-history-hint" role="status">
              Erst möglich, wenn alles übertragen ist.
            </span>
          )}
          {!isMobile && (
            <button
              type="button"
              className="mm-btn mm-btn--tonal"
              onClick={onClose}
              disabled={restoring}
            >
              Schließen
            </button>
          )}
          {list && (
            <button
              type="button"
              className="mm-btn mm-btn--primary"
              disabled={!shownDoc || restoring || unsent}
              onClick={() => void handleRestore()}
            >
              <IconRestore size={16} />
              <span>{restoring ? 'Stelle wieder her…' : 'Diesen Stand wiederherstellen'}</span>
            </button>
          )}
        </div>
      )}
    </DialogShell>
  );
}
