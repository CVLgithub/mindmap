import { generateId, isValidId, slugifyTitle } from './ids.js';
import { visibleCharacters } from './wholeCharacters.js';
import { computeLayout, estimateNodeSize } from './layout.js';
import {
  DEFAULT_LAYOUT,
  FORMAT_VERSION,
  NODE_COLOR_IDS,
  type CrossLink,
  type LayoutSettings,
  type MindmapDocument,
  type MindmapNode,
  type NavigationDirection,
  type NodeColorId,
  type NodeSide,
  type NodeTask,
  type Point,
  type Size,
  type TaskProgress,
} from './types.js';

function nowIso(override?: string): string {
  return override ?? new Date().toISOString();
}

function getNodeOrThrow(doc: MindmapDocument, nodeId: string): MindmapNode {
  const node = doc.nodes[nodeId];
  if (!node) {
    throw new Error(`Node "${nodeId}" not found.`);
  }
  return node;
}

export interface CreateMindmapOptions {
  id?: string;
  title?: string;
  rootId?: string;
  now?: string;
  layout?: Partial<LayoutSettings>;
}

export function createMindmap(options: CreateMindmapOptions = {}): MindmapDocument {
  const timestamp = nowIso(options.now);
  const title = options.title?.trim() || 'Neue Mindmap';
  const id = options.id ?? `${slugifyTitle(title)}-${generateId('m').slice(2, 8)}`;
  if (!isValidId(id)) {
    throw new Error(`Invalid mindmap id "${id}".`);
  }

  const rootId = options.rootId ?? 'root';
  if (!isValidId(rootId)) {
    throw new Error(`Invalid rootId "${rootId}".`);
  }

  const layout: LayoutSettings = {
    direction: options.layout?.direction ?? DEFAULT_LAYOUT.direction,
    horizontalGap: options.layout?.horizontalGap ?? DEFAULT_LAYOUT.horizontalGap,
    verticalGap: options.layout?.verticalGap ?? DEFAULT_LAYOUT.verticalGap,
  };

  const rootNode: MindmapNode = {
    id: rootId,
    parentId: null,
    childIds: [],
    text: title,
    color: null,
    collapsed: false,
    side: 'center',
    task: null,
    position: { x: 0, y: 0 },
    size: estimateNodeSize({
      text: title,
      parentId: null,
      task: null,
      attachments: [],
      paperlessLinks: [],
    }),
    attachments: [],
    paperlessLinks: [],
    createdAt: timestamp,
    updatedAt: timestamp,
  };

  const doc: MindmapDocument = {
    formatVersion: FORMAT_VERSION,
    id,
    title,
    createdAt: timestamp,
    updatedAt: timestamp,
    revision: 1,
    rootId,
    layout,
    nodes: {
      [rootId]: rootNode,
    },
    crossLinks: [],
  };

  return computeLayout(doc);
}

export function isDescendant(
  doc: MindmapDocument,
  ancestorId: string,
  candidateId: string,
): boolean {
  let currentId: string | null = candidateId;
  const visited = new Set<string>();

  while (currentId !== null) {
    if (visited.has(currentId)) return false;
    visited.add(currentId);
    const node: MindmapNode | undefined = doc.nodes[currentId];
    if (!node) return false;
    if (node.parentId === ancestorId) return true;
    currentId = node.parentId;
  }

  return false;
}

export function getSubtreeIds(doc: MindmapDocument, nodeId: string): string[] {
  const result: string[] = [];
  const stack: string[] = [nodeId];
  const visited = new Set<string>();

  while (stack.length > 0) {
    const currentId = stack.pop()!;
    if (visited.has(currentId)) continue;
    const node = doc.nodes[currentId];
    if (!node) continue;
    visited.add(currentId);
    result.push(currentId);
    for (let i = node.childIds.length - 1; i >= 0; i--) {
      stack.push(node.childIds[i]!);
    }
  }

  return result;
}

export function getVisibleNodeIds(doc: MindmapDocument): string[] {
  const visible: string[] = [];
  const visited = new Set<string>();

  const walk = (id: string): void => {
    if (visited.has(id)) return;
    const node = doc.nodes[id];
    if (!node) return;
    visited.add(id);
    visible.push(id);
    if (node.collapsed) return;
    for (const childId of node.childIds) {
      walk(childId);
    }
  };

  walk(doc.rootId);
  return visible;
}

export function getHiddenDescendantCount(doc: MindmapDocument, nodeId: string): number {
  const node = doc.nodes[nodeId];
  if (!node || !node.collapsed || node.childIds.length === 0) {
    return 0;
  }
  return getSubtreeIds(doc, nodeId).length - 1;
}

function chooseBalancedRootSide(doc: MindmapDocument): 'left' | 'right' {
  if (doc.layout.direction === 'right') {
    return 'right';
  }
  const root = doc.nodes[doc.rootId];
  if (!root) return 'right';

  let rightDirect = 0;
  let leftDirect = 0;
  let rightSubtreeCount = 0;
  let leftSubtreeCount = 0;

  for (const childId of root.childIds) {
    const child = doc.nodes[childId];
    if (!child) continue;
    const weight = getSubtreeIds(doc, childId).length;
    if (child.side === 'left') {
      leftDirect += 1;
      leftSubtreeCount += weight;
    } else {
      rightDirect += 1;
      rightSubtreeCount += weight;
    }
  }

  if (rightDirect !== leftDirect) {
    return rightDirect < leftDirect ? 'right' : 'left';
  }
  return rightSubtreeCount <= leftSubtreeCount ? 'right' : 'left';
}

function propagateSide(
  nodes: Record<string, MindmapNode>,
  rootOfSubtreeId: string,
  side: 'left' | 'right',
): void {
  const stack: string[] = [rootOfSubtreeId];
  while (stack.length > 0) {
    const currentId = stack.pop()!;
    const current = nodes[currentId];
    if (!current) continue;
    nodes[currentId] = { ...current, side };
    for (const childId of current.childIds) {
      stack.push(childId);
    }
  }
}

export interface AddChildOptions {
  id?: string;
  side?: 'left' | 'right';
  color?: NodeColorId | null;
  insertIndex?: number;
  task?: NodeTask | null;
  now?: string;
}

export function addChild(
  doc: MindmapDocument,
  parentId: string,
  text = 'Neuer Knoten',
  options: AddChildOptions = {},
): { doc: MindmapDocument; nodeId: string } {
  const parent = getNodeOrThrow(doc, parentId);
  const timestamp = nowIso(options.now);

  let nodeId = options.id ?? generateId('n');
  while (!options.id && doc.nodes[nodeId]) {
    nodeId = generateId('n');
  }
  if (!isValidId(nodeId)) {
    throw new Error(`Invalid node id "${nodeId}".`);
  }
  if (doc.nodes[nodeId]) {
    throw new Error(`Node id "${nodeId}" already exists.`);
  }

  let side: 'left' | 'right';
  if (parentId === doc.rootId) {
    if (doc.layout.direction === 'right') {
      side = 'right';
    } else {
      side = options.side ?? chooseBalancedRootSide(doc);
    }
  } else {
    side = parent.side === 'left' ? 'left' : 'right';
  }

  const task = options.task ?? null;
  const newNode: MindmapNode = {
    id: nodeId,
    parentId,
    childIds: [],
    text,
    color: options.color !== undefined ? options.color : null,
    collapsed: false,
    side,
    task,
    position: { x: parent.position.x, y: parent.position.y },
    size: estimateNodeSize({
      text,
      parentId,
      task,
      attachments: [],
      paperlessLinks: [],
    }),
    attachments: [],
    paperlessLinks: [],
    createdAt: timestamp,
    updatedAt: timestamp,
  };

  const nextChildIds = [...parent.childIds];
  if (options.insertIndex !== undefined) {
    const clamped = Math.max(0, Math.min(options.insertIndex, nextChildIds.length));
    nextChildIds.splice(clamped, 0, nodeId);
  } else {
    nextChildIds.push(nodeId);
  }

  const updatedParent: MindmapNode = {
    ...parent,
    collapsed: false, // Automatically expand collapsed parent
    childIds: nextChildIds,
    updatedAt: timestamp,
  };

  const nextDoc: MindmapDocument = {
    ...doc,
    updatedAt: timestamp,
    nodes: {
      ...doc.nodes,
      [parentId]: updatedParent,
      [nodeId]: newNode,
    },
  };

  return { doc: computeLayout(nextDoc), nodeId };
}

export interface AddSiblingOptions {
  id?: string;
  position?: 'after' | 'before';
  color?: NodeColorId | null;
  task?: NodeTask | null;
  now?: string;
}

export function addSibling(
  doc: MindmapDocument,
  nodeId: string,
  text = 'Neuer Knoten',
  options: AddSiblingOptions = {},
): { doc: MindmapDocument; nodeId: string } {
  const node = getNodeOrThrow(doc, nodeId);

  if (node.parentId === null || nodeId === doc.rootId) {
    return addChild(doc, doc.rootId, text, {
      id: options.id,
      color: options.color,
      task: options.task,
      now: options.now,
    });
  }

  const parent = getNodeOrThrow(doc, node.parentId);
  const idx = parent.childIds.indexOf(nodeId);
  const insertIndex =
    idx === -1
      ? parent.childIds.length
      : options.position === 'before'
        ? idx
        : idx + 1;

  return addChild(doc, parent.id, text, {
    id: options.id,
    side: node.side === 'left' || node.side === 'right' ? node.side : undefined,
    color: options.color,
    task: options.task,
    insertIndex,
    now: options.now,
  });
}

export interface RenameNodeOptions {
  syncRootTitle?: boolean;
  now?: string;
}

export function renameNode(
  doc: MindmapDocument,
  nodeId: string,
  text: string,
  options: RenameNodeOptions = {},
): MindmapDocument {
  const node = getNodeOrThrow(doc, nodeId);
  const timestamp = nowIso(options.now);

  const nextNode: MindmapNode = {
    ...node,
    text,
    size: estimateNodeSize({
      text,
      parentId: node.parentId,
      task: node.task,
      attachments: node.attachments,
      paperlessLinks: node.paperlessLinks,
    }),
    updatedAt: timestamp,
  };

  const shouldSyncTitle =
    nodeId === doc.rootId &&
    (options.syncRootTitle === true ||
      (options.syncRootTitle !== false && doc.title === node.text && text.trim().length > 0));

  const nextDoc: MindmapDocument = {
    ...doc,
    title: shouldSyncTitle ? text.trim() || doc.title : doc.title,
    updatedAt: timestamp,
    nodes: {
      ...doc.nodes,
      [nodeId]: nextNode,
    },
  };

  return computeLayout(nextDoc);
}

export function setMapTitle(
  doc: MindmapDocument,
  title: string,
  now?: string,
): MindmapDocument {
  const timestamp = nowIso(now);
  return {
    ...doc,
    title,
    updatedAt: timestamp,
  };
}

/** Renames a map. The central node keeps following the title until it gets a text of its own. */
export function renameMap(doc: MindmapDocument, title: string, now?: string): MindmapDocument {
  const trimmed = title.trim();
  if (!trimmed || doc.title === trimmed) return doc;
  return doc.nodes[doc.rootId]?.text === doc.title
    ? renameNode(doc, doc.rootId, trimmed, { now })
    : setMapTitle(doc, trimmed, now);
}

/** The color for a new main branch: the one that the fewest others have, in the order of the palette. */
export function pickNextBranchColor(doc: MindmapDocument): NodeColorId {
  const used = doc.nodes[doc.rootId]?.childIds.map((id) => doc.nodes[id]?.color) ?? [];
  const count = (color: NodeColorId) => used.filter((other) => other === color).length;
  return NODE_COLOR_IDS.reduce((best, color) => (count(color) < count(best) ? color : best));
}

/**
 * Resolves the effective branch color of a node by walking up to its nearest colored ancestor,
 * including the central root node (`root.color`). Own colors on branches or descendants override it.
 */
export function getEffectiveNodeColor(
  doc: MindmapDocument,
  nodeId: string,
): NodeColorId | null {
  let current: string | null = nodeId;
  const seen = new Set<string>();
  while (current !== null && !seen.has(current)) {
    seen.add(current);
    const node: MindmapNode | undefined = doc.nodes[current];
    if (!node) break;
    if (node.color !== null) return node.color;
    current = node.parentId;
  }
  return null;
}

/**
 * Computes the effective color for every node reachable from `doc.rootId`.
 * A color set on the root node flows down to all uncolored branches and their descendants;
 * any branch or node with its own color overrides the inherited color for itself and its subtree.
 */
export function computeEffectiveColors(
  doc: MindmapDocument,
): Map<string, NodeColorId | null> {
  const result = new Map<string, NodeColorId | null>();
  const stack: Array<{ id: string; inherited: NodeColorId | null }> = [
    { id: doc.rootId, inherited: null },
  ];
  while (stack.length > 0) {
    const { id, inherited } = stack.pop()!;
    if (result.has(id)) continue;
    const node = doc.nodes[id];
    if (!node) continue;
    const effective = node.color !== null ? node.color : inherited;
    result.set(id, effective);
    for (let i = node.childIds.length - 1; i >= 0; i -= 1) {
      stack.push({ id: node.childIds[i]!, inherited: effective });
    }
  }
  return result;
}

export function setLayoutOptions(
  doc: MindmapDocument,
  patch: Partial<LayoutSettings>,
  now?: string,
): MindmapDocument {
  const timestamp = nowIso(now);
  const nextDoc: MindmapDocument = {
    ...doc,
    updatedAt: timestamp,
    layout: {
      direction: patch.direction ?? doc.layout.direction,
      horizontalGap:
        patch.horizontalGap !== undefined
          ? Math.max(0, patch.horizontalGap)
          : doc.layout.horizontalGap,
      verticalGap:
        patch.verticalGap !== undefined
          ? Math.max(0, patch.verticalGap)
          : doc.layout.verticalGap,
    },
  };
  return computeLayout(nextDoc);
}

export function deleteNode(
  doc: MindmapDocument,
  nodeId: string,
  now?: string,
): MindmapDocument {
  if (nodeId === doc.rootId) {
    throw new Error('Cannot delete the root node.');
  }
  const node = getNodeOrThrow(doc, nodeId);
  const timestamp = nowIso(now);

  const removedIds = new Set(getSubtreeIds(doc, nodeId));
  const nextNodes: Record<string, MindmapNode> = {};

  for (const [id, existing] of Object.entries(doc.nodes)) {
    if (!removedIds.has(id)) {
      nextNodes[id] = existing;
    }
  }

  if (node.parentId && nextNodes[node.parentId]) {
    const parent = nextNodes[node.parentId]!;
    nextNodes[node.parentId] = {
      ...parent,
      childIds: parent.childIds.filter((cid) => cid !== nodeId),
      updatedAt: timestamp,
    };
  }

  const nextCrossLinks = doc.crossLinks.filter(
    (link) => !removedIds.has(link.fromId) && !removedIds.has(link.toId),
  );

  return computeLayout({
    ...doc,
    updatedAt: timestamp,
    nodes: nextNodes,
    crossLinks: nextCrossLinks,
  });
}

/**
 * Copies a node with everything below it and places the copy right after it. Attachments keep their
 * file, cross links are copied if both ends are part of the copy.
 */
export function duplicateSubtree(
  doc: MindmapDocument,
  nodeId: string,
  now?: string,
): { doc: MindmapDocument; nodeId: string } {
  const source = getNodeOrThrow(doc, nodeId);
  if (nodeId === doc.rootId || source.parentId === null) {
    throw new Error('Cannot duplicate the root node.');
  }
  const parent = getNodeOrThrow(doc, source.parentId);
  const timestamp = nowIso(now);

  const newIds = new Map(getSubtreeIds(doc, nodeId).map((id) => [id, generateId('n')]));
  const nodes = { ...doc.nodes };
  for (const [id, newId] of newIds) {
    const node = doc.nodes[id]!;
    nodes[newId] = {
      ...node,
      id: newId,
      parentId: id === nodeId ? parent.id : newIds.get(node.parentId!)!,
      childIds: node.childIds.map((childId) => newIds.get(childId)!),
      task: node.task && { ...node.task },
      attachments: node.attachments.map((att) => ({ ...att, id: generateId('att') })),
      paperlessLinks: node.paperlessLinks.map((link) => ({ ...link })),
      createdAt: timestamp,
      updatedAt: timestamp,
    };
    // At the same place the copy would cover the original
    delete nodes[newId].manualPosition;
  }

  const copyId = newIds.get(nodeId)!;
  const childIds = [...parent.childIds];
  childIds.splice(childIds.indexOf(nodeId) + 1, 0, copyId);
  nodes[parent.id] = { ...parent, childIds, updatedAt: timestamp };

  const crossLinks = doc.crossLinks.flatMap((link) => {
    const fromId = newIds.get(link.fromId);
    const toId = newIds.get(link.toId);
    return fromId && toId ? [{ ...link, id: generateId('link'), fromId, toId }] : [];
  });

  return {
    doc: computeLayout({
      ...doc,
      updatedAt: timestamp,
      nodes,
      crossLinks: [...doc.crossLinks, ...crossLinks],
    }),
    nodeId: copyId,
  };
}

export interface MoveNodeOptions {
  side?: 'left' | 'right';
  now?: string;
}

/** Returns the same document if the node is already exactly there. */
export function moveNode(
  doc: MindmapDocument,
  nodeId: string,
  newParentId: string,
  insertIndex?: number,
  options: MoveNodeOptions = {},
): MindmapDocument {
  if (nodeId === doc.rootId) {
    throw new Error('Cannot move the root node.');
  }
  const node = getNodeOrThrow(doc, nodeId);
  const newParent = getNodeOrThrow(doc, newParentId);

  if (nodeId === newParentId || isDescendant(doc, nodeId, newParentId)) {
    throw new Error('Cannot move a node into itself or its own descendant.');
  }

  const timestamp = nowIso(options.now);
  const nextNodes: Record<string, MindmapNode> = { ...doc.nodes };

  const oldParentId = node.parentId;
  if (oldParentId && nextNodes[oldParentId]) {
    const oldParent = nextNodes[oldParentId]!;
    nextNodes[oldParentId] = {
      ...oldParent,
      childIds: oldParent.childIds.filter((cid) => cid !== nodeId),
      updatedAt: timestamp,
    };
  }

  const targetParent = nextNodes[newParentId]!;
  const targetChildIds = [...targetParent.childIds];
  if (insertIndex !== undefined) {
    const clamped = Math.max(0, Math.min(insertIndex, targetChildIds.length));
    targetChildIds.splice(clamped, 0, nodeId);
  } else {
    targetChildIds.push(nodeId);
  }

  nextNodes[newParentId] = {
    ...targetParent,
    collapsed: false,
    childIds: targetChildIds,
    updatedAt: timestamp,
  };

  let targetSide: 'left' | 'right';
  if (newParentId === doc.rootId) {
    if (doc.layout.direction === 'right') {
      targetSide = 'right';
    } else if (options.side) {
      targetSide = options.side;
    } else if (node.side === 'left' || node.side === 'right') {
      targetSide = node.side;
    } else {
      targetSide = chooseBalancedRootSide(doc);
    }
  } else {
    targetSide = newParent.side === 'left' ? 'left' : 'right';
  }

  const reparented = oldParentId !== newParentId;
  const isSamePlace =
    !reparented &&
    !node.manualPosition &&
    !newParent.collapsed &&
    newParent.childIds.every((id, i) => id === targetChildIds[i]) &&
    getSubtreeIds(doc, nodeId).every((id) => doc.nodes[id]?.side === targetSide);
  if (isSamePlace) return doc;

  const oldPosition = { x: node.position.x, y: node.position.y };

  const movedNode: MindmapNode = {
    ...node,
    parentId: newParentId,
    side: targetSide,
    updatedAt: timestamp,
  };
  delete movedNode.manualPosition;
  nextNodes[nodeId] = movedNode;

  if (reparented) {
    // Reparenting into a different branch resets manual positions inside the moved subtree
    // so descendants cleanly follow the node into its new branch instead of staying stranded.
    for (const descId of getSubtreeIds(doc, nodeId)) {
      if (descId === nodeId) continue;
      const desc = nextNodes[descId];
      if (!desc) continue;
      if (desc.manualPosition) {
        const cleaned = { ...desc, updatedAt: timestamp };
        delete cleaned.manualPosition;
        nextNodes[descId] = cleaned;
      }
    }
  }

  propagateSide(nextNodes, nodeId, targetSide);

  let laidOut = computeLayout({
    ...doc,
    updatedAt: timestamp,
    nodes: nextNodes,
  });

  if (!reparented) {
    const newNode = laidOut.nodes[nodeId];
    if (newNode) {
      const dx = newNode.position.x - oldPosition.x;
      const dy = newNode.position.y - oldPosition.y;
      if (Math.abs(dx) > 0.01 || Math.abs(dy) > 0.01) {
        let shiftedAny = false;
        const shiftedNodes = { ...laidOut.nodes };
        for (const descId of getSubtreeIds(laidOut, nodeId)) {
          if (descId === nodeId) continue;
          const desc = shiftedNodes[descId];
          if (desc?.manualPosition) {
            shiftedNodes[descId] = {
              ...desc,
              position: { x: desc.position.x + dx, y: desc.position.y + dy },
              updatedAt: timestamp,
            };
            shiftedAny = true;
          }
        }
        if (shiftedAny) {
          laidOut = computeLayout({ ...laidOut, nodes: shiftedNodes });
        }
      }
    }
  }

  return laidOut;
}

export interface SetNodePositionOptions {
  /** Move the entire subtree along with this node (default: true). Set false to move only this node. */
  moveSubtree?: boolean;
  now?: string;
}

export function setNodePosition(
  doc: MindmapDocument,
  nodeId: string,
  position: Point,
  options: SetNodePositionOptions = {},
): MindmapDocument {
  const node = getNodeOrThrow(doc, nodeId);
  if (!Number.isFinite(position.x) || !Number.isFinite(position.y)) {
    throw new Error('Node position must have finite x and y coordinates.');
  }

  const timestamp = nowIso(options.now);
  const moveSubtree = options.moveSubtree !== false;
  const dx = position.x - node.position.x;
  const dy = position.y - node.position.y;

  const nextNodes: Record<string, MindmapNode> = { ...doc.nodes };

  let nextSide = node.side;
  if (
    node.parentId === doc.rootId &&
    doc.layout.direction === 'balanced' &&
    doc.nodes[doc.rootId]
  ) {
    const rootPos = doc.nodes[doc.rootId]!.position;
    if (Math.abs(position.x - rootPos.x) > 1) {
      nextSide = position.x < rootPos.x ? 'left' : 'right';
    }
  }

  if (moveSubtree) {
    for (const descId of getSubtreeIds(doc, nodeId)) {
      if (descId === nodeId) continue;
      const desc = nextNodes[descId];
      if (!desc) continue;
      if (desc.manualPosition) {
        nextNodes[descId] = {
          ...desc,
          position: { x: desc.position.x + dx, y: desc.position.y + dy },
          updatedAt: timestamp,
        };
      }
    }
  } else if (!node.collapsed) {
    // Pin direct non-manual children at their current positions so moving only this node leaves them in place.
    for (const childId of node.childIds) {
      const child = nextNodes[childId];
      if (child && !child.manualPosition) {
        nextNodes[childId] = {
          ...child,
          manualPosition: true,
          updatedAt: timestamp,
        };
      }
    }
  }

  nextNodes[nodeId] = {
    ...node,
    side: nextSide,
    position: { x: position.x, y: position.y },
    manualPosition: true,
    updatedAt: timestamp,
  };

  if (
    node.parentId === doc.rootId &&
    (nextSide === 'left' || nextSide === 'right') &&
    nextSide !== node.side
  ) {
    propagateSide(nextNodes, nodeId, nextSide);
  }

  return computeLayout({
    ...doc,
    updatedAt: timestamp,
    nodes: nextNodes,
  });
}

export interface ResetNodePositionOptions {
  includeSubtree?: boolean;
  now?: string;
}

export function resetNodePosition(
  doc: MindmapDocument,
  nodeId: string,
  options: ResetNodePositionOptions = {},
): MindmapDocument {
  getNodeOrThrow(doc, nodeId);
  const timestamp = nowIso(options.now);
  const targetIds = options.includeSubtree ? getSubtreeIds(doc, nodeId) : [nodeId];
  let changed = false;
  const nextNodes: Record<string, MindmapNode> = { ...doc.nodes };

  for (const id of targetIds) {
    const existing = nextNodes[id];
    if (existing?.manualPosition) {
      const cleaned = { ...existing, updatedAt: timestamp };
      delete cleaned.manualPosition;
      nextNodes[id] = cleaned;
      changed = true;
    }
  }

  if (!changed) {
    return doc;
  }

  return computeLayout({
    ...doc,
    updatedAt: timestamp,
    nodes: nextNodes,
  });
}

export function resetLayout(doc: MindmapDocument, now?: string): MindmapDocument {
  const timestamp = nowIso(now);
  let changed = false;
  const nextNodes: Record<string, MindmapNode> = {};

  for (const [id, existing] of Object.entries(doc.nodes)) {
    if (existing.manualPosition) {
      const cleaned = { ...existing, updatedAt: timestamp };
      delete cleaned.manualPosition;
      nextNodes[id] = cleaned;
      changed = true;
    } else {
      nextNodes[id] = existing;
    }
  }

  if (!changed) {
    return computeLayout(doc);
  }

  return computeLayout({
    ...doc,
    updatedAt: timestamp,
    nodes: nextNodes,
  });
}

export function hasManualPositions(doc: MindmapDocument): boolean {
  for (const node of Object.values(doc.nodes)) {
    if (node.manualPosition) return true;
  }
  return false;
}

export function reorderSibling(
  doc: MindmapDocument,
  nodeId: string,
  direction: 'up' | 'down',
  now?: string,
): MindmapDocument {
  if (nodeId === doc.rootId) return doc;
  const node = getNodeOrThrow(doc, nodeId);
  if (!node.parentId) return doc;
  const parent = getNodeOrThrow(doc, node.parentId);

  const sameSideIds = parent.childIds.filter((cid) => {
    const sib = doc.nodes[cid];
    if (!sib) return false;
    if (parent.id === doc.rootId && doc.layout.direction === 'balanced') {
      return sib.side === node.side;
    }
    return true;
  });

  const sidePos = sameSideIds.indexOf(nodeId);
  if (sidePos === -1) return doc;
  const targetSidePos = direction === 'up' ? sidePos - 1 : sidePos + 1;
  if (targetSidePos < 0 || targetSidePos >= sameSideIds.length) return doc;

  const swapSiblingId = sameSideIds[targetSidePos]!;
  const rawIndex = parent.childIds.indexOf(swapSiblingId);
  if (rawIndex === -1) return doc;

  return moveNode(doc, nodeId, parent.id, rawIndex, {
    side: node.side === 'left' || node.side === 'right' ? node.side : undefined,
    now,
  });
}

export function toggleCollapse(
  doc: MindmapDocument,
  nodeId: string,
  collapsed?: boolean,
  now?: string,
): MindmapDocument {
  const node = getNodeOrThrow(doc, nodeId);
  const timestamp = nowIso(now);
  const nextCollapsed = collapsed !== undefined ? collapsed : !node.collapsed;

  if (nextCollapsed === node.collapsed) {
    return doc;
  }

  const nextDoc: MindmapDocument = {
    ...doc,
    updatedAt: timestamp,
    nodes: {
      ...doc.nodes,
      [nodeId]: {
        ...node,
        collapsed: nextCollapsed,
        updatedAt: timestamp,
      },
    },
  };

  return computeLayout(nextDoc);
}

export function setNodeColor(
  doc: MindmapDocument,
  nodeId: string,
  color: NodeColorId | null,
  now?: string,
): MindmapDocument {
  const node = getNodeOrThrow(doc, nodeId);
  const timestamp = nowIso(now);

  return {
    ...doc,
    updatedAt: timestamp,
    nodes: {
      ...doc.nodes,
      [nodeId]: {
        ...node,
        color,
        updatedAt: timestamp,
      },
    },
  };
}

export function setNodeTask(
  doc: MindmapDocument,
  nodeId: string,
  task: NodeTask | null,
  now?: string,
): MindmapDocument {
  const node = getNodeOrThrow(doc, nodeId);
  const timestamp = nowIso(now);

  const nextNode: MindmapNode = {
    ...node,
    task: task ? { checked: Boolean(task.checked) } : null,
    size: estimateNodeSize({
      text: node.text,
      parentId: node.parentId,
      task,
      attachments: node.attachments,
      paperlessLinks: node.paperlessLinks,
    }),
    updatedAt: timestamp,
  };

  return computeLayout({
    ...doc,
    updatedAt: timestamp,
    nodes: {
      ...doc.nodes,
      [nodeId]: nextNode,
    },
  });
}

export function toggleNodeTask(
  doc: MindmapDocument,
  nodeId: string,
  now?: string,
): MindmapDocument {
  const node = getNodeOrThrow(doc, nodeId);
  const nextTask: NodeTask | null = node.task === null ? { checked: false } : null;
  return setNodeTask(doc, nodeId, nextTask, now);
}

export function toggleTaskChecked(
  doc: MindmapDocument,
  nodeId: string,
  now?: string,
): MindmapDocument {
  const node = getNodeOrThrow(doc, nodeId);
  const nextTask: NodeTask =
    node.task === null ? { checked: true } : { checked: !node.task.checked };
  return setNodeTask(doc, nodeId, nextTask, now);
}

export function setNodeSize(
  doc: MindmapDocument,
  nodeId: string,
  size: Size,
  now?: string,
): MindmapDocument {
  return setNodeSizes(doc, [{ id: nodeId, size }], now);
}

/** Same as `setNodeSize` for each of them, but arranges the map only once. */
export function setNodeSizes(
  doc: MindmapDocument,
  updates: ReadonlyArray<{ id: string; size: Size }>,
  now?: string,
): MindmapDocument {
  if (updates.length === 0) return doc;
  const timestamp = nowIso(now);
  const nodes = { ...doc.nodes };
  for (const { id, size } of updates) {
    const node = getNodeOrThrow(doc, id);
    if (
      !Number.isFinite(size.width) ||
      size.width <= 0 ||
      !Number.isFinite(size.height) ||
      size.height <= 0
    ) {
      throw new Error('Node size must have positive finite width and height.');
    }
    nodes[id] = {
      ...node,
      size: { width: size.width, height: size.height },
      updatedAt: timestamp,
    };
  }
  return computeLayout({ ...doc, updatedAt: timestamp, nodes });
}

export function setNodeNote(
  doc: MindmapDocument,
  nodeId: string,
  note: string | undefined,
  now?: string,
): MindmapDocument {
  const node = getNodeOrThrow(doc, nodeId);
  if ((note ?? '') === (node.note ?? '')) return doc;
  const timestamp = nowIso(now);
  const nextNode: MindmapNode = {
    ...node,
    updatedAt: timestamp,
  };
  if (note === undefined || note.length === 0) {
    delete nextNode.note;
  } else {
    nextNode.note = note;
  }

  return {
    ...doc,
    updatedAt: timestamp,
    nodes: {
      ...doc.nodes,
      [nodeId]: nextNode,
    },
  };
}

export interface AddCrossLinkOptions {
  id?: string;
  now?: string;
}

export function addCrossLink(
  doc: MindmapDocument,
  fromId: string,
  toId: string,
  label = '',
  color: NodeColorId | null = null,
  options: AddCrossLinkOptions = {},
): { doc: MindmapDocument; linkId: string } {
  getNodeOrThrow(doc, fromId);
  getNodeOrThrow(doc, toId);
  if (fromId === toId) {
    throw new Error('Cannot create a cross-link from a node to itself.');
  }
  const duplicate = doc.crossLinks.some(
    (l) =>
      (l.fromId === fromId && l.toId === toId) ||
      (l.fromId === toId && l.toId === fromId),
  );
  if (duplicate) {
    throw new Error('A cross-link between these nodes already exists.');
  }

  const timestamp = nowIso(options.now);
  let linkId = options.id ?? generateId('link');
  while (!options.id && doc.crossLinks.some((l) => l.id === linkId)) {
    linkId = generateId('link');
  }
  if (!isValidId(linkId)) {
    throw new Error(`Invalid crossLink id "${linkId}".`);
  }
  if (doc.crossLinks.some((l) => l.id === linkId)) {
    throw new Error(`CrossLink id "${linkId}" already exists.`);
  }

  const link: CrossLink = {
    id: linkId,
    fromId,
    toId,
    label,
    color,
  };

  return {
    doc: {
      ...doc,
      updatedAt: timestamp,
      crossLinks: [...doc.crossLinks, link],
    },
    linkId,
  };
}

export const MAX_CROSS_LINK_LABEL = 40;

/**
 * The label to store when somebody has been in the field for it. Only what is typed has a limit: older and
 * imported labels can be longer, and looking at one must not cut it.
 */
export function crossLinkLabelAfterEdit(typed: string, before: string): string {
  const label = typed.trim();
  if (typed === before || label === before.trim()) return before;
  const limit = Math.max(MAX_CROSS_LINK_LABEL, visibleCharacters(before).length);
  return visibleCharacters(label).slice(0, limit).join('').trim();
}

export interface UpdateCrossLinkPatch {
  fromId?: string;
  toId?: string;
  label?: string;
  color?: NodeColorId | null;
}

export function updateCrossLink(
  doc: MindmapDocument,
  linkId: string,
  patch: UpdateCrossLinkPatch,
  now?: string,
): MindmapDocument {
  const idx = doc.crossLinks.findIndex((l) => l.id === linkId);
  if (idx === -1) {
    throw new Error(`CrossLink "${linkId}" not found.`);
  }

  const current = doc.crossLinks[idx]!;
  const nextFromId = patch.fromId ?? current.fromId;
  const nextToId = patch.toId ?? current.toId;

  getNodeOrThrow(doc, nextFromId);
  getNodeOrThrow(doc, nextToId);
  if (nextFromId === nextToId) {
    throw new Error('CrossLink cannot connect a node to itself.');
  }
  if (nextFromId !== current.fromId || nextToId !== current.toId) {
    const duplicate = doc.crossLinks.some(
      (l) =>
        l.id !== linkId &&
        ((l.fromId === nextFromId && l.toId === nextToId) ||
          (l.fromId === nextToId && l.toId === nextFromId)),
    );
    if (duplicate) {
      throw new Error('A cross-link between these nodes already exists.');
    }
  }

  const updated: CrossLink = {
    ...current,
    fromId: nextFromId,
    toId: nextToId,
    label: patch.label !== undefined ? patch.label : current.label,
    color: patch.color !== undefined ? patch.color : current.color,
  };

  const nextLinks = [...doc.crossLinks];
  nextLinks[idx] = updated;

  return {
    ...doc,
    updatedAt: nowIso(now),
    crossLinks: nextLinks,
  };
}

export function removeCrossLink(
  doc: MindmapDocument,
  linkId: string,
  now?: string,
): MindmapDocument {
  const nextLinks = doc.crossLinks.filter((l) => l.id !== linkId);
  if (nextLinks.length === doc.crossLinks.length) {
    return doc;
  }
  return {
    ...doc,
    updatedAt: nowIso(now),
    crossLinks: nextLinks,
  };
}

/**
 * Counts task progress across all descendants of `nodeId` recursively
 * (excluding `nodeId` itself).
 */
export function getTaskProgress(doc: MindmapDocument, nodeId: string): TaskProgress {
  const node = doc.nodes[nodeId];
  if (!node) {
    return { done: 0, total: 0 };
  }

  let done = 0;
  let total = 0;
  const stack: string[] = [...node.childIds];
  const visited = new Set<string>([nodeId]);

  while (stack.length > 0) {
    const currentId = stack.pop()!;
    if (visited.has(currentId)) continue;
    visited.add(currentId);
    const current = doc.nodes[currentId];
    if (!current) continue;
    if (current.task !== null) {
      total += 1;
      if (current.task.checked) {
        done += 1;
      }
    }
    for (const childId of current.childIds) {
      stack.push(childId);
    }
  }

  return { done, total };
}

/**
 * Computes descendant task progress for every node in a single O(N) post-order pass.
 */
export function getAllTaskProgress(doc: MindmapDocument): Map<string, TaskProgress> {
  const result = new Map<string, TaskProgress>();
  const visited = new Set<string>();

  const compute = (nodeId: string): TaskProgress => {
    if (visited.has(nodeId)) {
      return result.get(nodeId) ?? { done: 0, total: 0 };
    }
    visited.add(nodeId);
    const node = doc.nodes[nodeId];
    if (!node) {
      const empty = { done: 0, total: 0 };
      result.set(nodeId, empty);
      return empty;
    }

    let descendantDone = 0;
    let descendantTotal = 0;

    for (const childId of node.childIds) {
      const child = doc.nodes[childId];
      if (!child) continue;
      const childDesc = compute(childId);
      descendantDone += childDesc.done;
      descendantTotal += childDesc.total;
      if (child.task !== null) {
        descendantTotal += 1;
        if (child.task.checked) {
          descendantDone += 1;
        }
      }
    }

    const progress: TaskProgress = { done: descendantDone, total: descendantTotal };
    result.set(nodeId, progress);
    return progress;
  };

  if (doc.nodes[doc.rootId]) {
    compute(doc.rootId);
  }
  for (const id of Object.keys(doc.nodes)) {
    if (!result.has(id)) {
      compute(id);
    }
  }

  return result;
}

function getEffectiveSide(doc: MindmapDocument, node: MindmapNode): NodeSide {
  if (node.id === doc.rootId || node.parentId === null) {
    return 'center';
  }
  if (node.side === 'left' || node.side === 'right') {
    return node.side;
  }
  return node.position.x < 0 ? 'left' : 'right';
}

function pickClosestByY(doc: MindmapDocument, candidateIds: string[], targetY: number): string | null {
  let bestId: string | null = null;
  let bestDist = Infinity;

  for (const id of candidateIds) {
    const candidate = doc.nodes[id];
    if (!candidate) continue;
    const dist = Math.abs(candidate.position.y - targetY);
    if (dist < bestDist) {
      bestDist = dist;
      bestId = id;
    }
  }

  return bestId;
}

/**
 * Arrow-key navigation between visible nodes.
 * Combines tree-aware left/right/sibling traversal with geometric fallback for up/down.
 */
export function findNextNodeByDirection(
  doc: MindmapDocument,
  nodeId: string,
  direction: NavigationDirection,
): string | null {
  const current = doc.nodes[nodeId];
  if (!current) return null;

  const visibleIds = getVisibleNodeIds(doc);
  const visibleSet = new Set(visibleIds);
  if (!visibleSet.has(nodeId)) return null;

  const side = getEffectiveSide(doc, current);

  if (direction === 'right' || direction === 'left') {
    if (side === 'center') {
      if (current.collapsed) return null;
      const sideChildren = current.childIds.filter((cid) => {
        if (!visibleSet.has(cid)) return false;
        const child = doc.nodes[cid];
        if (!child) return false;
        return getEffectiveSide(doc, child) === direction;
      });
      return pickClosestByY(doc, sideChildren, current.position.y);
    }

    const movingDeeper =
      (side === 'right' && direction === 'right') ||
      (side === 'left' && direction === 'left');

    if (movingDeeper) {
      if (current.collapsed) return null;
      const visibleChildren = current.childIds.filter((cid) => visibleSet.has(cid));
      return pickClosestByY(doc, visibleChildren, current.position.y);
    }

    // Moving back toward root
    if (current.parentId && visibleSet.has(current.parentId)) {
      return current.parentId;
    }
    return null;
  }

  // Up / Down navigation
  if (current.parentId !== null) {
    const parent = doc.nodes[current.parentId];
    if (parent) {
      const siblings = parent.childIds
        .filter((cid) => {
          if (!visibleSet.has(cid)) return false;
          const sib = doc.nodes[cid];
          if (!sib) return false;
          return parent.id === doc.rootId ? getEffectiveSide(doc, sib) === side : true;
        })
        .sort((a, b) => doc.nodes[a]!.position.y - doc.nodes[b]!.position.y);

      const idx = siblings.indexOf(nodeId);
      if (idx !== -1) {
        if (direction === 'up' && idx > 0) {
          return siblings[idx - 1]!;
        }
        if (direction === 'down' && idx < siblings.length - 1) {
          return siblings[idx + 1]!;
        }
      }
    }
  }

  // Geometric fallback: nearest visible node strictly above/below on the same side
  let bestId: string | null = null;
  let bestScore = Infinity;

  for (const candidateId of visibleIds) {
    if (candidateId === nodeId) continue;
    const candidate = doc.nodes[candidateId];
    if (!candidate) continue;

    if (side !== 'center') {
      const candidateSide = getEffectiveSide(doc, candidate);
      if (candidateSide !== side) continue;
    }

    const dy = candidate.position.y - current.position.y;
    if (direction === 'up' && dy >= -0.5) continue;
    if (direction === 'down' && dy <= 0.5) continue;

    const absDy = Math.abs(dy);
    const absDx = Math.abs(candidate.position.x - current.position.x);
    const score = absDy + absDx * 0.6;
    if (score < bestScore) {
      bestScore = score;
      bestId = candidateId;
    }
  }

  return bestId;
}
