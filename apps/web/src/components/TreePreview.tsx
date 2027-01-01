import React, { useEffect, useMemo, useRef } from 'react';
import type { MindmapDocument } from '@mindmap/core';
import { previewRows, type MissingNodes } from '../state/previewRows';
import { anzahl } from '../utils/format';

interface TreePreviewProps {
  doc: MindmapDocument;
  /** Marked nodes that are gone today. `tops` get a button to bring their branch back. */
  missing?: MissingNodes;
  onBringBack?: (nodeId: string) => void;
}

/** The nodes of a map as an indented list, only to look at. */
export function TreePreview({ doc, missing, onBringBack }: TreePreviewProps): React.ReactElement {
  const rows = useMemo(() => previewRows(doc, missing), [doc, missing]);
  const firstMissing = rows.find((row) => row.kind === 'node' && missing?.tops.has(row.id))?.id;
  const firstMissingRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    firstMissingRef.current?.scrollIntoView({ block: 'nearest' });
  }, [firstMissing]);

  return (
    <div className="mm-tree-preview">
      {rows.map((row) => {
        if (row.kind === 'gap') {
          return (
            <div key={`gap:${row.id}`} className="mm-tree-more">
              … {anzahl(row.count, 'weiterer Knoten', 'weitere Knoten')}
            </div>
          );
        }
        const { id, depth } = row;
        const { text: written, task } = doc.nodes[id]!;
        const text = written || 'Leerer Knoten';
        const isMissing = missing?.all.has(id) ?? false;
        return (
          <div
            key={id}
            ref={id === firstMissing ? firstMissingRef : undefined}
            className={`mm-tree-row${depth === 0 ? ' is-root' : ''}${isMissing ? ' is-missing' : ''}`}
            style={{ paddingLeft: `${Math.min(depth, 5) * 14}px` }}
          >
            <span className="mm-tree-bullet" aria-hidden="true">
              {!task ? '·' : task.checked ? '✓' : '○'}
            </span>
            <span className="mm-tree-text">
              {text}
              {isMissing && <span className="mm-sr-only"> (fehlt heute)</span>}
            </span>
            {missing?.tops.has(id) && (
              <button
                type="button"
                className="mm-btn mm-btn--tonal mm-tree-action"
                aria-label={`Ast „${text}“ zurückholen`}
                onClick={() => onBringBack?.(id)}
              >
                Ast zurückholen
              </button>
            )}
          </div>
        );
      })}
    </div>
  );
}
