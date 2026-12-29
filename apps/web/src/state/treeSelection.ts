import {
  computeLayout,
  getSubtreeIds,
  type MindmapDocument,
  type MindmapNode,
} from '@mindmap/core';

/** The node to select after deleting: the next one at this place, else the previous one, else the parent. */
export function nodeAfterDelete(doc: MindmapDocument, nodeId: string): string {
  const node = doc.nodes[nodeId];
  const parent = node?.parentId ? doc.nodes[node.parentId] : undefined;
  if (!node || !parent) return doc.rootId;
  // Main branches on the other side of the map are neighbours in the list, but not on screen
  const siblings = parent.childIds.filter((id) => doc.nodes[id]?.side === node.side);
  const index = siblings.indexOf(nodeId);
  return siblings[index + 1] ?? siblings[index - 1] ?? parent.id;
}

/** The node itself, or the closest ancestor that is not hidden in a collapsed branch. */
export function visibleNode(doc: MindmapDocument, nodeId: string): string {
  let visible = nodeId;
  for (let node = doc.nodes[nodeId]; node?.parentId; node = doc.nodes[node.parentId]) {
    if (doc.nodes[node.parentId]?.collapsed) visible = node.parentId;
  }
  return visible;
}

/** Opens all collapsed branches the node is hidden in. Returns the same document if it is visible. */
export function expandAncestors(doc: MindmapDocument, nodeId: string): MindmapDocument {
  const nodes = { ...doc.nodes };
  let changed = false;
  for (let id = doc.nodes[nodeId]?.parentId; id; id = doc.nodes[id]?.parentId) {
    const ancestor = doc.nodes[id];
    if (!ancestor?.collapsed) continue;
    nodes[id] = { ...ancestor, collapsed: false };
    changed = true;
  }
  return changed ? computeLayout({ ...doc, nodes }) : doc;
}

/** Nodes whose text or note contains the query, in tree order, also inside collapsed branches. */
export function findNodes(doc: MindmapDocument, query: string): string[] {
  const q = query.trim().toLowerCase();
  if (!q) return [];
  return getSubtreeIds(doc, doc.rootId).filter((id) => {
    const node = doc.nodes[id]!;
    return node.text.toLowerCase().includes(q) || (node.note?.toLowerCase().includes(q) ?? false);
  });
}

/** What the user changed about a node, without values derived by the layout and without folding. */
function contentOf(node: MindmapNode): string {
  const { position: _p, size: _s, updatedAt: _u, childIds: _c, collapsed: _f, ...content } = node;
  return JSON.stringify(content);
}

/**
 * The node to select after undo or redo: where something came back or changed. If nodes only
 * disappeared, the selection stays, or moves to the closest remaining ancestor. The result may be hidden
 * in a branch that was opened for a search in between.
 */
export function nodeAfterHistoryStep(
  before: MindmapDocument,
  after: MindmapDocument,
  selectedId: string | null,
): string | null {
  const ids = getSubtreeIds(after, after.rootId);
  const restored = ids.find((id) => !before.nodes[id]);
  if (restored) return restored;

  let changed = ids.filter((id) => contentOf(before.nodes[id]!) !== contentOf(after.nodes[id]!));
  if (changed.length === 0) {
    changed = ids.filter((id) => before.nodes[id]!.collapsed !== after.nodes[id]!.collapsed);
  }
  if (changed.length > 0) {
    return selectedId && changed.includes(selectedId) ? selectedId : changed[0]!;
  }

  let id = selectedId;
  while (id && !after.nodes[id]) id = before.nodes[id]?.parentId ?? after.rootId;
  return id && visibleNode(after, id);
}
