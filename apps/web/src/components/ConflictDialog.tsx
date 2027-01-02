import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  bezierSvgPath,
  computeCrossLinkRoutes,
  getVisibleNodeIds,
  rectOfNode,
  type MindmapDocument,
  type Rect,
} from '@mindmap/core';
import type { ConflictState } from '../state/useMindmapSession';
import { compareVersions } from '../utils/compareVersions';
import { errorText } from '../utils/errorText';
import { formatDateTime } from '../utils/format';
import { DialogShell } from './DialogShell';

interface ConflictDialogProps {
  open: boolean;
  conflict: ConflictState | null;
  /** Loads the other version again. Returns true if it has changed since. */
  onRefresh: () => Promise<boolean>;
  onKeepBoth: () => Promise<void>;
  onKeepLocal: () => Promise<void>;
  onKeepServer: () => Promise<void>;
  onLater: () => void;
}

const MAX_LISTED = 5;

function MiniMapPreview({
  doc,
  onlyInThis,
  different,
}: {
  doc: MindmapDocument;
  onlyInThis: Set<string>;
  different: Set<string>;
}): React.ReactElement {
  const visibleIds = useMemo(() => getVisibleNodeIds(doc), [doc]);

  const { viewBox, edges, crossLinkPaths } = useMemo(() => {
    let minX = Infinity;
    let minY = Infinity;
    let maxX = -Infinity;
    let maxY = -Infinity;

    const nodeRects = new Map<string, Rect>();
    for (const id of visibleIds) {
      const n = doc.nodes[id];
      if (!n) continue;
      const r = rectOfNode(n);
      nodeRects.set(id, r);
      if (r.left < minX) minX = r.left;
      if (r.top < minY) minY = r.top;
      if (r.right > maxX) maxX = r.right;
      if (r.bottom > maxY) maxY = r.bottom;
    }

    const routes = doc.crossLinks.length > 0 ? computeCrossLinkRoutes(doc.crossLinks, nodeRects) : [];
    for (const route of routes) {
      if (route.bounds.left < minX) minX = route.bounds.left;
      if (route.bounds.top < minY) minY = route.bounds.top;
      if (route.bounds.right > maxX) maxX = route.bounds.right;
      if (route.bounds.bottom > maxY) maxY = route.bounds.bottom;
    }

    if (!Number.isFinite(minX)) {
      minX = -120;
      minY = -60;
      maxX = 120;
      maxY = 60;
    }

    const pad = 40;
    const vb = `${minX - pad} ${minY - pad} ${Math.max(100, maxX - minX + pad * 2)} ${Math.max(80, maxY - minY + pad * 2)}`;

    const edgeList: Array<{ id: string; d: string }> = [];
    const visSet = new Set(visibleIds);
    for (const id of visibleIds) {
      const node = doc.nodes[id];
      if (!node || !node.parentId || !visSet.has(node.parentId)) continue;
      const parent = doc.nodes[node.parentId];
      if (!parent) continue;
      const isLeft = node.side === 'left' || node.position.x < parent.position.x;
      const p0x = parent.position.x + (isLeft ? -parent.size.width / 2 : parent.size.width / 2);
      const p0y = parent.position.y;
      const p3x = node.position.x + (isLeft ? node.size.width / 2 : -node.size.width / 2);
      const p3y = node.position.y;
      const dx = p3x - p0x;
      edgeList.push({
        id: `${parent.id}-${node.id}`,
        d: `M ${p0x} ${p0y} C ${p0x + 0.5 * dx} ${p0y} ${p3x - 0.5 * dx} ${p3y} ${p3x} ${p3y}`,
      });
    }

    return {
      viewBox: vb,
      edges: edgeList,
      crossLinkPaths: routes.map((r) => ({ id: r.id, d: bezierSvgPath(r.curve) })),
    };
  }, [doc, visibleIds]);

  return (
    <div className="mm-conflict-preview" aria-hidden="true">
      <svg viewBox={viewBox} preserveAspectRatio="xMidYMid meet" className="mm-conflict-svg">
        {edges.map((e) => (
          <path key={e.id} d={e.d} className="mm-conflict-edge" />
        ))}
        {crossLinkPaths.map((l) => (
          <path
            key={l.id}
            d={l.d}
            className="mm-conflict-edge"
            strokeDasharray="6 4"
          />
        ))}
        {visibleIds.map((id) => {
          const n = doc.nodes[id];
          if (!n) return null;
          const isRoot = id === doc.rootId;
          const isAdded = onlyInThis.has(id);
          const isChanged = different.has(id);
          let cls = isRoot ? 'mm-conflict-node--root' : 'mm-conflict-node';
          if (isAdded) cls += ' mm-conflict-node--added';
          else if (isChanged) cls += ' mm-conflict-node--changed';

          return (
            <g key={id}>
              <rect
                x={n.position.x - n.size.width / 2}
                y={n.position.y - n.size.height / 2}
                width={n.size.width}
                height={n.size.height}
                rx={isRoot ? 14 : 8}
                className={cls}
              />
            </g>
          );
        })}
      </svg>
    </div>
  );
}

export function ConflictDialog({
  open,
  conflict,
  onRefresh,
  onKeepBoth,
  onKeepLocal,
  onKeepServer,
  onLater,
}: ConflictDialogProps): React.ReactElement | null {
  const [busy, setBusy] = useState<'both' | 'local' | 'server' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [mobileTab, setMobileTab] = useState<'local' | 'server'>('local');

  useEffect(() => {
    if (!open) return;
    setError(null);
    setBusy(null);
  }, [open]);

  const refreshRef = useRef(onRefresh);
  refreshRef.current = onRefresh;
  // The other device may have gone on since the conflict was reported
  useEffect(() => {
    if (!open) return;
    let cancelled = false;
    refreshRef.current().then(
      (changed) => {
        if (changed && !cancelled) setError('Die andere Fassung wurde inzwischen noch geändert.');
      },
      () => {}, // checked again before every action
    );
    return () => {
      cancelled = true;
    };
  }, [open]);

  const localDoc = conflict?.localDoc;
  const serverDoc = conflict?.serverDoc;
  const diff = useMemo(
    () => (localDoc && serverDoc ? compareVersions(localDoc, serverDoc) : null),
    [localDoc, serverDoc],
  );

  const runAction = async (
    kind: 'both' | 'local' | 'server',
    fn: () => Promise<void>,
  ) => {
    setBusy(kind);
    setError(null);
    try {
      await fn();
    } catch (err) {
      setError(errorText(err, 'Das hat nicht geklappt.'));
    } finally {
      setBusy(null);
    }
  };

  if (!open || !conflict || !diff) return null;

  const renderVersionCard = (
    title: string,
    versionDoc: MindmapDocument,
    onlyInThis: Set<string>,
    hiddenOnMobile: boolean,
  ) => {
    const listed = [...onlyInThis, ...diff.different].slice(0, MAX_LISTED);
    return (
      <div className={`mm-conflict-card${hiddenOnMobile ? ' mm-conflict-card--mobile-hidden' : ''}`}>
        <div className="mm-conflict-card-head">
          <span className="mm-conflict-card-title">{title}</span>
          <span className="mm-conflict-card-meta">
            Geändert {formatDateTime(versionDoc.updatedAt)} · {Object.keys(versionDoc.nodes).length}{' '}
            Knoten
          </span>
        </div>
        <MiniMapPreview doc={versionDoc} onlyInThis={onlyInThis} different={diff.different} />
        {listed.length > 0 && (
          <ul className="mm-conflict-highlights">
            {listed.map((id) => {
              const isOnly = onlyInThis.has(id);
              return (
                <li key={id} className={`mm-conflict-hl mm-conflict-hl--${isOnly ? 'only' : 'changed'}`}>
                  <span className="mm-conflict-hl-tag">{isOnly ? '+' : '~'}</span>
                  <span className="mm-conflict-hl-text">
                    {versionDoc.nodes[id]?.text || 'Leerer Knoten'}
                  </span>
                </li>
              );
            })}
          </ul>
        )}
      </div>
    );
  };

  return (
    <DialogShell
      className="mm-conflict-dialog"
      labelledBy="mm-conflict-title"
      describedBy="mm-conflict-desc"
      onEnter={() => {
        if (!busy) void runAction('both', onKeepBoth);
      }}
      onClose={onLater}
      canClose={busy === null}
    >
      <div className="mm-conflict-header">
        <h2 id="mm-conflict-title" className="mm-conflict-title">
          Zwei Fassungen
        </h2>
        {/* Both take the same room, so that nothing moves when an error appears */}
        <div className="mm-conflict-message">
          <p
            id="mm-conflict-desc"
            className="mm-conflict-desc"
            style={error ? { visibility: 'hidden' } : undefined}
          >
            Diese Mindmap wurde auf einem anderen Gerät geändert, während du hier gearbeitet hast. Wähle, was gelten soll.
          </p>
          {error && (
            <p
              ref={(el) => el?.scrollIntoView({ block: 'nearest' })}
              className="mm-conflict-desc mm-conflict-desc--error"
              role="alert"
            >
              {error}
            </p>
          )}
        </div>
        <p className="mm-conflict-summary">{diff.summary}</p>
      </div>

      <div className="mm-segmented mm-conflict-segmented" role="tablist" aria-label="Fassung wählen">
        <button
          type="button"
          role="tab"
          aria-selected={mobileTab === 'local'}
          className={`mm-segmented-btn${mobileTab === 'local' ? ' is-active' : ''}`}
          onClick={() => setMobileTab('local')}
        >
          Dieses Gerät
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={mobileTab === 'server'}
          className={`mm-segmented-btn${mobileTab === 'server' ? ' is-active' : ''}`}
          onClick={() => setMobileTab('server')}
        >
          Andere Fassung
        </button>
      </div>

      <div className="mm-conflict-columns">
        {renderVersionCard(
          'Dieses Gerät',
          conflict.localDoc,
          diff.onlyHere,
          mobileTab !== 'local',
        )}
        {renderVersionCard(
          'Andere Fassung',
          conflict.serverDoc,
          diff.onlyThere,
          mobileTab !== 'server',
        )}
      </div>

      <div className="mm-conflict-footer">
        <button
          type="button"
          className="mm-btn mm-btn--ghost"
          onClick={onLater}
          disabled={busy !== null}
        >
          Später
        </button>
        <div className="mm-conflict-actions">
          <button
            type="button"
            className="mm-btn mm-btn--tonal"
            disabled={busy !== null}
            onClick={() => void runAction('server', onKeepServer)}
          >
            {busy === 'server' ? 'Übernehme…' : 'Andere übernehmen'}
          </button>
          <button
            type="button"
            className="mm-btn mm-btn--tonal"
            disabled={busy !== null}
            onClick={() => void runAction('local', onKeepLocal)}
          >
            {busy === 'local' ? 'Übernehme…' : 'Diese behalten'}
          </button>
          <button
            type="button"
            className="mm-btn mm-btn--primary"
            disabled={busy !== null}
            onClick={() => void runAction('both', onKeepBoth)}
          >
            {busy === 'both' ? 'Speichere…' : 'Beide behalten'}
          </button>
        </div>
      </div>
    </DialogShell>
  );
}
