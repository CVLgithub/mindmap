import { getSubtreeIds, type MindmapDocument, type MindmapNode } from '@mindmap/core';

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

/** What the user changed about a node, without values derived by the layout. */
function contentOf(node: MindmapNode): string {
  const { position: _p, size: _s, updatedAt: _u, childIds: _c, ...content } = node;
  return JSON.stringify(content);
}

/**
 * The node to select after undo or redo: where something came back or changed. If nodes only
 * disappeared, the selection stays, or moves to the closest remaining ancestor.
 */
export function nodeAfterHistoryStep(
  before: MindmapDocument,
  after: MindmapDocument,
  selectedId: string | null,
): string | null {
  const ids = getSubtreeIds(after, after.rootId);
  const restored = ids.find((id) => !before.nodes[id]);
  if (restored) return visibleNode(after, restored);

  const changed = ids.filter((id) => {
    const old = before.nodes[id]!;
    const now = after.nodes[id]!;
    return old !== now && contentOf(old) !== contentOf(now);
  });
  if (changed.length > 0) {
    const target = selectedId && changed.includes(selectedId) ? selectedId : changed[0]!;
    return visibleNode(after, target);
  }

  let id = selectedId;
  while (id && !after.nodes[id]) id = before.nodes[id]?.parentId ?? after.rootId;
  return id && visibleNode(after, id);
}
