import React, { useEffect, useMemo, useRef } from 'react';
import type { MindmapDocument } from '@mindmap/core';

const MAX_ROWS = 400;

interface Row {
  id: string;
  text: string;
  depth: number;
  checked?: boolean;
}

interface TreePreviewProps {
  doc: MindmapDocument;
  /** Marked nodes that are gone today. `tops` get a button to bring their branch back. */
  missing?: { all: Set<string>; tops: Set<string> };
  onBringBack?: (nodeId: string) => void;
}

/** The nodes of a map as an indented list, only to look at. */
export function TreePreview({ doc, missing, onBringBack }: TreePreviewProps): React.ReactElement {
  const rows = useMemo(() => {
    const out: Row[] = [];
    const walk = (id: string, depth: number) => {
      const node = doc.nodes[id];
      if (!node || out.length >= MAX_ROWS) return;
      out.push({ id, text: node.text || 'Leerer Knoten', depth, checked: node.task?.checked });
      for (const childId of node.childIds) walk(childId, depth + 1);
    };
    walk(doc.rootId, 0);
    return out;
  }, [doc]);
  const firstMissing = rows.find((row) => missing?.tops.has(row.id))?.id;
  const firstMissingRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    firstMissingRef.current?.scrollIntoView({ block: 'nearest' });
  }, [firstMissing]);
  const more = Object.keys(doc.nodes).length - rows.length;

  return (
    <div className="mm-tree-preview">
      {rows.map((row) => (
        <div
          key={row.id}
          ref={row.id === firstMissing ? firstMissingRef : undefined}
          className={`mm-tree-row${row.depth === 0 ? ' is-root' : ''}${missing?.all.has(row.id) ? ' is-missing' : ''}`}
          style={{ paddingLeft: `${Math.min(row.depth, 5) * 14}px` }}
        >
          <span className="mm-tree-bullet" aria-hidden="true">
            {row.checked === undefined ? '·' : row.checked ? '✓' : '○'}
          </span>
          <span className="mm-tree-text">
            {row.text}
            {missing?.all.has(row.id) && <span className="mm-sr-only"> (fehlt heute)</span>}
          </span>
          {missing?.tops.has(row.id) && (
            <button
              type="button"
              className="mm-btn mm-btn--tonal mm-tree-action"
              aria-label={`Ast „${row.text}“ zurückholen`}
              onClick={() => onBringBack?.(row.id)}
            >
              Ast zurückholen
            </button>
          )}
        </div>
      ))}
      {more > 0 && <div className="mm-tree-more">… und {more} weitere Knoten</div>}
    </div>
  );
}
