import { computeLayout, type MindmapDocument, type MindmapNode } from '@mindmap/core';
import { computeEffectiveColors } from '../utils/format';

/** The nodes of an older version that are gone today, and which of them are the top of a lost branch. */
export function missingNodes(
  version: MindmapDocument,
  current: MindmapDocument,
): { all: Set<string>; tops: Set<string> } {
  const all = new Set(Object.keys(version.nodes).filter((id) => !current.nodes[id]));
  all.delete(version.rootId);
  const tops = new Set([...all].filter((id) => !all.has(version.nodes[id]!.parentId!)));
  return { all, tops };
}

/**
 * Brings back a lost branch from an older version: under its old parent, otherwise as a main branch.
 * Nodes that were only moved away stay where they are today.
 */
export function restoreBranch(
  current: MindmapDocument,
  version: MindmapDocument,
  nodeId: string,
): MindmapDocument {
  const top = version.nodes[nodeId];
  if (!top || current.nodes[nodeId]) return current;

  const now = new Date().toISOString();
  const oldParent = top.parentId ? version.nodes[top.parentId] : undefined;
  const parent = (oldParent && current.nodes[oldParent.id]) ?? current.nodes[current.rootId]!;
  const nodes: Record<string, MindmapNode> = { ...current.nodes };

  const bringBack = (id: string, parentId: string) => {
    const node = version.nodes[id]!;
    const childIds = node.childIds.filter((childId) => version.nodes[childId] && !current.nodes[childId]);
    nodes[id] = { ...node, parentId, childIds, updatedAt: now };
    for (const childId of childIds) bringBack(childId, id);
  };
  bringBack(nodeId, parent.id);
  if (parent.id !== oldParent?.id) {
    // A main branch needs its own color, it had the one of the branch around it
    nodes[nodeId] = {
      ...nodes[nodeId]!,
      color: computeEffectiveColors(version).get(nodeId) ?? null,
      side: undefined,
    };
  }

  // After the nearest neighbour above that is still there
  const before = oldParent?.childIds.slice(0, oldParent.childIds.indexOf(nodeId)) ?? [];
  const neighbour = before.reverse().find((id) => parent.childIds.includes(id));
  const childIds = [...parent.childIds];
  const atOldPlace = parent.id === oldParent?.id;
  childIds.splice(neighbour ? childIds.indexOf(neighbour) + 1 : atOldPlace ? 0 : childIds.length, 0, nodeId);
  nodes[parent.id] = { ...parent, childIds, updatedAt: now };

  const known = new Set(current.crossLinks.map((link) => link.id));
  const crossLinks = version.crossLinks.filter(
    (link) => !known.has(link.id) && nodes[link.fromId] && nodes[link.toId] &&
      (!current.nodes[link.fromId] || !current.nodes[link.toId]),
  );
  return computeLayout({
    ...current,
    updatedAt: now,
    nodes,
    crossLinks: [...current.crossLinks, ...crossLinks],
  });
}
