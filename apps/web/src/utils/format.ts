import {
  NODE_COLOR_IDS,
  type MindmapDocument,
  type NodeColorId,
} from '@mindmap/core';

export interface BranchColorMeta {
  id: NodeColorId;
  label: string;
  className: string;
  dotVar: string;
}

export const BRANCH_COLORS: readonly BranchColorMeta[] = [
  { id: 'blue', label: 'Blau', className: 'mm-c1', dotVar: 'var(--mm-dot-blue)' },
  { id: 'teal', label: 'Petrol', className: 'mm-c2', dotVar: 'var(--mm-dot-teal)' },
  { id: 'green', label: 'Grün', className: 'mm-c3', dotVar: 'var(--mm-dot-green)' },
  { id: 'amber', label: 'Ocker', className: 'mm-c4', dotVar: 'var(--mm-dot-amber)' },
  { id: 'orange', label: 'Kupfer', className: 'mm-c5', dotVar: 'var(--mm-dot-orange)' },
  { id: 'red', label: 'Ziegel', className: 'mm-c6', dotVar: 'var(--mm-dot-red)' },
  { id: 'purple', label: 'Violett', className: 'mm-c7', dotVar: 'var(--mm-dot-purple)' },
  { id: 'slate', label: 'Schiefer', className: 'mm-c8', dotVar: 'var(--mm-dot-slate)' },
];

const COLOR_CLASS_MAP: Record<NodeColorId, string> = {
  blue: 'mm-c1 mm-color-blue',
  teal: 'mm-c2 mm-color-teal',
  green: 'mm-c3 mm-color-green',
  amber: 'mm-c4 mm-color-amber',
  orange: 'mm-c5 mm-color-orange',
  red: 'mm-c6 mm-color-red',
  purple: 'mm-c7 mm-color-purple',
  slate: 'mm-c8 mm-color-slate',
};

export function getBranchColorClass(color: NodeColorId | null): string {
  if (!color) return 'mm-c8 mm-color-slate';
  return COLOR_CLASS_MAP[color];
}

export function getBranchDotVar(color: NodeColorId | null): string {
  if (!color) return 'var(--mm-dot-slate)';
  return `var(--mm-dot-${color})`;
}

export function computeEffectiveColors(
  doc: MindmapDocument,
): Map<string, NodeColorId | null> {
  const result = new Map<string, NodeColorId | null>();
  const visited = new Set<string>();

  const walk = (nodeId: string, inherited: NodeColorId | null): void => {
    if (visited.has(nodeId)) return;
    visited.add(nodeId);
    const node = doc.nodes[nodeId];
    if (!node) return;

    const effective =
      nodeId === doc.rootId ? null : node.color !== null ? node.color : inherited;
    result.set(nodeId, effective);

    for (const childId of node.childIds) {
      walk(childId, effective);
    }
  };

  walk(doc.rootId, null);
  return result;
}

export function computeNodeDepths(doc: MindmapDocument): Map<string, number> {
  const depths = new Map<string, number>();
  const visited = new Set<string>();

  const walk = (nodeId: string, depth: number): void => {
    if (visited.has(nodeId)) return;
    visited.add(nodeId);
    const node = doc.nodes[nodeId];
    if (!node) return;
    depths.set(nodeId, depth);
    for (const childId of node.childIds) {
      walk(childId, depth + 1);
    }
  };

  walk(doc.rootId, 0);
  return depths;
}

/**
 * Picks the next unused branch color (1 -> 8, cycling around when all 8 are used).
 */
export function pickNextBranchColor(doc: MindmapDocument): NodeColorId {
  const root = doc.nodes[doc.rootId];
  if (!root) return NODE_COLOR_IDS[0];

  const usedCounts = new Map<NodeColorId, number>();
  for (const c of NODE_COLOR_IDS) {
    usedCounts.set(c, 0);
  }

  for (const childId of root.childIds) {
    const child = doc.nodes[childId];
    if (child && child.color) {
      usedCounts.set(child.color, (usedCounts.get(child.color) ?? 0) + 1);
    }
  }

  let bestColor: NodeColorId = NODE_COLOR_IDS[0];
  let bestCount = Infinity;
  for (const c of NODE_COLOR_IDS) {
    const count = usedCounts.get(c) ?? 0;
    if (count < bestCount) {
      bestCount = count;
      bestColor = c;
    }
  }
  return bestColor;
}

export function extractFirstBranchColors(doc: MindmapDocument, max = 3): NodeColorId[] {
  const root = doc.nodes[doc.rootId];
  if (!root) return [];
  const colors: NodeColorId[] = [];
  for (const cid of root.childIds) {
    const child = doc.nodes[cid];
    if (child && child.color && colors.indexOf(child.color) === -1) {
      colors.push(child.color);
      if (colors.length >= max) break;
    }
  }
  return colors;
}

export function computeTotalTaskProgress(doc: MindmapDocument): { done: number; total: number } {
  let done = 0;
  let total = 0;
  for (const node of Object.values(doc.nodes)) {
    if (node.task !== null) {
      total += 1;
      if (node.task.checked) done += 1;
    }
  }
  return { done, total };
}

export function formatRelativeTime(iso: string): string {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '';
  const diffMs = Date.now() - date.getTime();
  const diffMin = Math.floor(diffMs / 60000);
  if (diffMin < 1) return 'gerade eben';
  if (diffMin < 60) return `vor ${diffMin} Min.`;
  const diffHours = Math.floor(diffMin / 60);
  if (diffHours < 24) return `vor ${diffHours} Std.`;
  const diffDays = Math.floor(diffHours / 24);
  if (diffDays === 1) return 'gestern';
  if (diffDays < 7) return `vor ${diffDays} Tagen`;
  return formatShortDate(date);
}

export function formatDateTime(iso: string): string {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '';
  const now = new Date();
  const sameDay =
    date.getDate() === now.getDate() &&
    date.getMonth() === now.getMonth() &&
    date.getFullYear() === now.getFullYear();

  const time = formatTime(date);
  if (sameDay) return `heute, ${time}`;

  const yesterday = new Date(now.getTime() - 86400000);
  const isYesterday =
    date.getDate() === yesterday.getDate() &&
    date.getMonth() === yesterday.getMonth() &&
    date.getFullYear() === yesterday.getFullYear();
  if (isYesterday) return `gestern, ${time}`;

  return `${formatShortDate(date)}, ${time}`;
}

export function formatTime(dateInput: Date | string): string {
  const date = typeof dateInput === 'string' ? new Date(dateInput) : dateInput;
  if (Number.isNaN(date.getTime())) return '';
  const hh = String(date.getHours()).padStart(2, '0');
  const mm = String(date.getMinutes()).padStart(2, '0');
  return `${hh}:${mm}`;
}

export function formatShortDate(dateInput: Date | string): string {
  const date = typeof dateInput === 'string' ? new Date(dateInput) : dateInput;
  if (Number.isNaN(date.getTime())) return '';
  const dd = String(date.getDate()).padStart(2, '0');
  const mm = String(date.getMonth() + 1).padStart(2, '0');
  const yyyy = date.getFullYear();
  return `${dd}.${mm}.${yyyy}`;
}

export function formatDayMonth(dateInput: Date | string): string {
  const date = typeof dateInput === 'string' ? new Date(dateInput) : dateInput;
  if (Number.isNaN(date.getTime())) return '';
  const dd = String(date.getDate()).padStart(2, '0');
  const mm = String(date.getMonth() + 1).padStart(2, '0');
  return `${dd}.${mm}.`;
}

export function formatTrashRetention(deletedAtIso: string): string {
  const deleted = new Date(deletedAtIso);
  if (Number.isNaN(deleted.getTime())) return '';
  const expiry = new Date(deleted.getTime() + 30 * 86400000);
  return `Gelöscht am ${formatDayMonth(deleted)} · endgültig am ${formatDayMonth(expiry)}`;
}

export function formatZoomPercent(zoom: number): string {
  return `${Math.round(zoom * 100)} %`;
}

export interface ConflictDiff {
  addedIds: Set<string>;
  changedIds: Set<string>;
  removedIds: Set<string>;
  highlights: Array<{ kind: 'added' | 'changed' | 'removed'; text: string }>;
}

/**
 * Compares `targetDoc` against `baseDoc`:
 * - addedIds: nodes in targetDoc not in baseDoc
 * - changedIds: nodes in both whose text/task/color/parent/note changed
 * - removedIds: nodes in baseDoc not in targetDoc
 */
export function computeDocumentDiff(
  targetDoc: MindmapDocument,
  baseDoc: MindmapDocument,
): ConflictDiff {
  const addedIds = new Set<string>();
  const changedIds = new Set<string>();
  const removedIds = new Set<string>();
  const highlights: Array<{ kind: 'added' | 'changed' | 'removed'; text: string }> = [];

  for (const [id, node] of Object.entries(targetDoc.nodes)) {
    const other = baseDoc.nodes[id];
    if (!other) {
      addedIds.add(id);
      if (highlights.length < 5) {
        highlights.push({ kind: 'added', text: node.text || 'Leerer Knoten' });
      }
    } else if (
      node.text !== other.text ||
      node.parentId !== other.parentId ||
      node.color !== other.color ||
      (node.task?.checked ?? null) !== (other.task?.checked ?? null) ||
      Boolean(node.task) !== Boolean(other.task) ||
      (node.note ?? '') !== (other.note ?? '')
    ) {
      changedIds.add(id);
      if (highlights.length < 5) {
        highlights.push({ kind: 'changed', text: node.text || 'Leerer Knoten' });
      }
    }
  }

  for (const [id, node] of Object.entries(baseDoc.nodes)) {
    if (!targetDoc.nodes[id]) {
      removedIds.add(id);
      if (highlights.length < 5) {
        highlights.push({ kind: 'removed', text: node.text || 'Leerer Knoten' });
      }
    }
  }

  return { addedIds, changedIds, removedIds, highlights };
}

export function isMacPlatform(): boolean {
  if (typeof navigator === 'undefined') return false;
  const nav = navigator as Navigator & { userAgentData?: { platform?: string } };
  const plat = nav.userAgentData?.platform || navigator.platform || navigator.userAgent || '';
  return /mac|iphone|ipad|ipod/i.test(plat);
}
