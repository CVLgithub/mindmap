import type { MindmapDocument } from '@mindmap/core';

export const MAX_PREVIEW_ROWS = 400;

/** Nodes that are gone today. `tops` are those whose parent is still there. */
export interface MissingNodes {
  all: ReadonlySet<string>;
  tops: ReadonlySet<string>;
}

export type PreviewRow =
  | { kind: 'node'; id: string; depth: number }
  /** In place of nodes that are left out here. */
  | { kind: 'gap'; id: string; count: number };

/** The nodes of a map in the order of the outline. Long maps are cut, but every branch that is missing today is there. */
export function previewRows(
  doc: MindmapDocument,
  missing?: MissingNodes,
  max = MAX_PREVIEW_ROWS,
): PreviewRow[] {
  const nodes: Array<{ id: string; depth: number }> = [];
  const walk = (id: string, depth: number) => {
    const node = doc.nodes[id];
    if (!node) return;
    nodes.push({ id, depth });
    for (const childId of node.childIds) walk(childId, depth + 1);
  };
  walk(doc.rootId, 0);

  const shown = new Set(nodes.slice(0, max).map(({ id }) => id));
  for (const top of missing?.tops ?? []) {
    // With the nodes above it, to see where it belongs
    for (let id: string | null = top; id && !shown.has(id); id = doc.nodes[id]?.parentId ?? null) shown.add(id);
  }
  let room = max;
  for (const { id } of nodes) {
    if (room > 0 && missing?.all.has(id) && !shown.has(id)) {
      shown.add(id);
      room -= 1;
    }
  }

  const rows: PreviewRow[] = [];
  for (const { id, depth } of nodes) {
    const last = rows.at(-1);
    if (shown.has(id)) rows.push({ kind: 'node', id, depth });
    else if (last?.kind === 'gap') last.count += 1;
    else rows.push({ kind: 'gap', id, count: 1 });
  }
  return rows;
}
