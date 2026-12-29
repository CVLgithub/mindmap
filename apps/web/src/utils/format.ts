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

/** Heading of a day in a list: „Heute“, „Gestern“, „Samstag, 27.12.2026“. */
export function formatDay(iso: string): string {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '';
  const day = formatShortDate(date);
  const now = new Date();
  if (day === formatShortDate(now)) return 'Heute';
  if (day === formatShortDate(new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1))) {
    return 'Gestern';
  }
  return `${date.toLocaleDateString('de-DE', { weekday: 'long' })}, ${day}`;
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

export function formatZoomPercent(zoom: number): string {
  return `${Math.round(zoom * 100)} %`;
}

export function isMacPlatform(): boolean {
  if (typeof navigator === 'undefined') return false;
  const nav = navigator as Navigator & { userAgentData?: { platform?: string } };
  const plat = nav.userAgentData?.platform || navigator.platform || navigator.userAgent || '';
  return /mac|iphone|ipad|ipod/i.test(plat);
}

export function isTouchDevice(): boolean {
  if (typeof window === 'undefined') return false;
  return window.matchMedia?.('(pointer: coarse)').matches ?? false;
}

/** Extracts unique http(s) URLs from a note text, stripping trailing sentence punctuation. */
export function extractNoteLinks(note: string | null | undefined): string[] {
  if (!note) return [];
  const matches = note.match(/https?:\/\/[^\s<>"'`]+/gi);
  if (!matches) return [];
  const seen = new Set<string>();
  const out: string[] = [];
  for (const raw of matches) {
    let url = raw;
    // Strip trailing sentence punctuation while preserving balanced parentheses (e.g. Wikipedia URLs)
    while (url.length > 0) {
      const last = url[url.length - 1]!;
      if (/[.,;:!?]/.test(last)) {
        url = url.slice(0, -1);
      } else if (last === ')') {
        const opens = (url.match(/\(/g) ?? []).length;
        const closes = (url.match(/\)/g) ?? []).length;
        if (closes > opens) url = url.slice(0, -1);
        else break;
      } else if (last === ']') {
        const opens = (url.match(/\[/g) ?? []).length;
        const closes = (url.match(/\]/g) ?? []).length;
        if (closes > opens) url = url.slice(0, -1);
        else break;
      } else {
        break;
      }
    }
    try {
      const parsed = new URL(url);
      if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') continue;
    } catch {
      continue;
    }
    if (!seen.has(url)) {
      seen.add(url);
      out.push(url);
    }
  }
  return out;
}

/** Short multi-line preview of a note for hover tooltips (S3-07). */
export function formatNotePreview(
  note: string | null | undefined,
  maxLines = 3,
  maxChars = 180,
): string {
  if (!note) return '';
  const trimmed = note.trim();
  if (!trimmed) return '';
  const allLines = trimmed.split(/\r?\n/);
  const lines = allLines.slice(0, maxLines);
  let text = lines.join('\n');
  let truncated = allLines.length > maxLines;
  if (text.length > maxChars) {
    text = text.slice(0, maxChars).trimEnd();
    truncated = true;
  }
  return truncated ? `${text}…` : text;
}

/** Formats a German singular/plural count, e.g. anzahl(1, 'Knoten', 'Knoten') or anzahl(2, 'Anhang', 'Anhänge'). */
export function anzahl(count: number, einzahl: string, mehrzahl: string): string {
  return count === 1 ? `1 ${einzahl}` : `${count} ${mehrzahl}`;
}

/**
 * Formats a keyboard shortcut for the active OS (S7-09).
 * Input tokens separated by '+': mod, alt, shift, Enter, Left, Right, Up, Down, Backspace, or key char.
 * Example: kuerzel('mod+alt+S') -> '⌥⌘S' on macOS, 'Strg+Alt+S' on Windows/Linux.
 */
export function kuerzel(combo: string, mac: boolean = isMacPlatform()): string {
  const parts = combo.split('+').map((p) => p.trim()).filter(Boolean);
  if (mac) {
    // macOS conventional modifier order: ⌃ ⌥ ⇧ ⌘
    const mods: string[] = [];
    const rest: string[] = [];
    for (const p of parts) {
      const low = p.toLowerCase();
      if (low === 'ctrl') mods.push('⌃');
      else if (low === 'alt') mods.push('⌥');
      else if (low === 'shift') mods.push('⇧');
      else if (low === 'mod') mods.push('⌘');
      else if (low === 'enter') rest.push('↵');
      else if (low === 'left') rest.push('←');
      else if (low === 'right') rest.push('→');
      else if (low === 'up') rest.push('↑');
      else if (low === 'down') rest.push('↓');
      else if (low === 'backspace') rest.push('⌫');
      else if (low === 'plus') rest.push('+');
      else if (low === 'minus') rest.push('−');
      else rest.push(p);
    }
    const order = ['⌃', '⌥', '⇧', '⌘'];
    mods.sort((a, b) => order.indexOf(a) - order.indexOf(b));
    return [...mods, ...rest].join('');
  }
  return parts
    .map((p) => {
      const low = p.toLowerCase();
      if (low === 'mod' || low === 'ctrl') return 'Strg';
      if (low === 'alt') return 'Alt';
      if (low === 'shift') return 'Umschalt';
      if (low === 'enter') return 'Enter';
      if (low === 'left') return '←';
      if (low === 'right') return '→';
      if (low === 'up') return '↑';
      if (low === 'down') return '↓';
      if (low === 'backspace') return 'Entf';
      if (low === 'plus') return '+';
      if (low === 'minus') return '−';
      return p;
    })
    .join('+');
}
