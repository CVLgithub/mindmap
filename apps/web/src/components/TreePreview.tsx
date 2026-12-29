import React, { useMemo } from 'react';
import type { MindmapDocument } from '@mindmap/core';

const MAX_ROWS = 400;

interface Row {
  id: string;
  text: string;
  depth: number;
  checked?: boolean;
}

/** The nodes of a map as an indented list, only to look at. */
export function TreePreview({ doc }: { doc: MindmapDocument }): React.ReactElement {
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
  const more = Object.keys(doc.nodes).length - rows.length;

  return (
    <div className="mm-tree-preview">
      {rows.map((row) => (
        <div
          key={row.id}
          className={`mm-tree-row${row.depth === 0 ? ' is-root' : ''}`}
          style={{ paddingLeft: `${Math.min(row.depth, 5) * 14}px` }}
        >
          <span className="mm-tree-bullet" aria-hidden="true">
            {row.checked === undefined ? '·' : row.checked ? '✓' : '○'}
          </span>
          <span>{row.text}</span>
        </div>
      ))}
      {more > 0 && <div className="mm-tree-more">… und {more} weitere Knoten</div>}
    </div>
  );
}
