import { getHiddenDescendantCount, getTaskProgress } from './operations.js';
import type { CrossLink, MindmapDocument, MindmapNode, TaskProgress } from './types.js';

/** Strips LaTeX dollar delimiters so formulas read cleanly via their LaTeX text. */
export function readableNodeText(text: string): string {
  const cleaned = text
    .replace(/\\?\$\$/g, ' ')
    .replace(/(?<!\\)\$/g, '')
    .replace(/\\\$/g, '$')
    .replace(/\s+/g, ' ')
    .trim();
  return cleaned.length > 0 ? cleaned : 'Leerer Knoten';
}

export interface NodeAccessibleOptions {
  progress?: TaskProgress;
  hiddenCount?: number;
}

/**
 * Spoken label for a node in VoiceOver / screen readers (S7-03 & S7-04):
 * "Kraft 1, Aufgabe offen, 1 von 2 erledigt, Notiz, eingeklappt, 3 verborgen".
 */
export function formatNodeAccessibleLabel(
  doc: MindmapDocument,
  nodeId: string,
  options?: NodeAccessibleOptions,
): string {
  const node: MindmapNode | undefined = doc.nodes[nodeId];
  if (!node) return '';

  const parts: string[] = [readableNodeText(node.text)];

  if (node.task !== null) {
    parts.push(node.task.checked ? 'Aufgabe erledigt' : 'Aufgabe offen');
  }

  const progress = options?.progress ?? getTaskProgress(doc, nodeId);
  if (progress.total > 0) {
    parts.push(`${progress.done} von ${progress.total} erledigt`);
  }

  if (node.note && node.note.trim().length > 0) {
    parts.push('Notiz');
  }

  if (node.collapsed && node.childIds.length > 0) {
    parts.push('eingeklappt');
    const hidden = options?.hiddenCount ?? getHiddenDescendantCount(doc, nodeId);
    if (hidden > 0) {
      parts.push(`${hidden} verborgen`);
    }
  }

  return parts.join(', ');
}

/** 1-based position and sibling count for aria-posinset / aria-setsize. */
export function getNodeSiblingPosition(
  doc: MindmapDocument,
  nodeId: string,
): { posInSet: number; setSize: number } {
  const node = doc.nodes[nodeId];
  if (!node || !node.parentId) return { posInSet: 1, setSize: 1 };
  const parent = doc.nodes[node.parentId];
  if (!parent || parent.childIds.length === 0) return { posInSet: 1, setSize: 1 };
  const idx = parent.childIds.indexOf(nodeId);
  return {
    posInSet: idx >= 0 ? idx + 1 : 1,
    setSize: parent.childIds.length,
  };
}

/** Spoken label for a cross-link in VoiceOver / screen readers (web & macOS identical). */
export function formatCrossLinkAccessibleLabel(
  doc: MindmapDocument,
  link: CrossLink,
): string {
  const fromText = readableNodeText(doc.nodes[link.fromId]?.text ?? '');
  const toText = readableNodeText(doc.nodes[link.toId]?.text ?? '');
  const trimmed = link.label.trim();
  if (trimmed.length > 0) {
    return `Querverbindung von ${fromText} zu ${toText}, Beschriftung: ${trimmed}`;
  }
  return `Querverbindung von ${fromText} zu ${toText}`;
}
