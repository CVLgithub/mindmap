import type { MindmapDocument } from '@mindmap/core';

export type SearchMatchType = 'title' | 'node' | 'note' | 'crossLink' | 'paperless';

export interface SearchResultItem {
  mapId: string;
  mapTitle: string;
  nodeId: string;
  nodeText: string;
  matchType: SearchMatchType;
  breadcrumb: string[];
  snippet: string;
}

export interface SearchRebuildStats {
  indexedMaps: number;
  indexedNodes: number;
}

/** Lower is better. */
const PRIORITY: Record<SearchMatchType, number> = { title: 0, node: 1, note: 2, crossLink: 3, paperless: 3 };

const SNIPPET_LENGTH = 140;

/** A node as the results show it. */
interface IndexedNode {
  text: string;
  parent: IndexedNode | null;
}

interface IndexedEntry {
  type: SearchMatchType;
  nodeId: string;
  /** Null if a damaged map names a node that does not exist. */
  node: IndexedNode | null;
  text: string;
  lower: string;
}

interface IndexedMap {
  id: string;
  title: string;
  updatedAt: string;
  nodeCount: number;
  entries: IndexedEntry[];
}

interface Match {
  score: number;
  titleRank: number;
  map: IndexedMap;
  entry: IndexedEntry;
}

const NEEDS_CLEANING = /[^\S ]|  |^ | $/;

function cleanSingleLine(text: string): string {
  // Most texts are clean already, and then no copy of them is needed
  return NEEDS_CLEANING.test(text) ? text.replace(/\s+/g, ' ').trim() : text;
}

function breadcrumbOf(map: IndexedMap, entry: IndexedEntry): string[] {
  if (entry.type === 'title') return [map.title];
  const path: string[] = [];
  const visited = new Set<IndexedNode>();
  for (let node = entry.node; node && !visited.has(node); node = node.parent) {
    visited.add(node);
    path.push(node.text);
  }
  return path.reverse();
}

const graphemes = new Intl.Segmenter(undefined, { granularity: 'grapheme' });

/** Where the character begins that `at` is in, as somebody sees it. An emoji can be made of a dozen. */
function startOfCharacter(text: string, at: number): number {
  return graphemes.segment(text).containing(at)?.index ?? text.length;
}

function buildSnippet(text: string, firstToken: string): string {
  const cleaned = cleanSingleLine(text);
  if (cleaned.length <= SNIPPET_LENGTH) return cleaned;

  const idx = cleaned.toLowerCase().indexOf(firstToken);
  if (idx === -1) return `${cleaned.slice(0, startOfCharacter(cleaned, SNIPPET_LENGTH - 1))}…`;

  const start = startOfCharacter(cleaned, Math.max(0, idx - SNIPPET_LENGTH / 2));
  const end = startOfCharacter(cleaned, start + SNIPPET_LENGTH);
  return `${start > 0 ? '…' : ''}${cleaned.slice(start, end)}${end < cleaned.length ? '…' : ''}`;
}

/** The best matches so far, in order. Of equal ones the first stays in front. */
class BestMatches {
  readonly list: Match[] = [];

  constructor(private readonly limit: number) {}

  add(score: number, titleRank: number, map: IndexedMap, entry: IndexedEntry): void {
    const { list, limit } = this;
    const isBefore = (other: Match) => score < other.score || (score === other.score && titleRank < other.titleRank);
    if (list.length >= limit && !isBefore(list[limit - 1]!)) return;
    let low = 0;
    let high = list.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (isBefore(list[middle]!)) high = middle;
      else low = middle + 1;
    }
    list.splice(low, 0, { score, titleRank, map, entry });
    if (list.length > limit) list.pop();
  }
}

/**
 * Pure in-memory global search index across all mindmaps.
 * No database — LiveSearch builds it from `daten/*\/map.json` and keeps it up to date.
 */
export class SearchIndex {
  private readonly maps = new Map<string, IndexedMap>();
  /** Position of every title in alphabetical order, null if titles have changed since. */
  private titleRanks: Map<string, number> | null = null;

  upsertMap(doc: MindmapDocument): void {
    const nodes = Object.values(doc.nodes);
    const indexed = new Map<string, IndexedNode>();
    for (const node of nodes) indexed.set(node.id, { text: cleanSingleLine(node.text), parent: null });
    for (const node of nodes) {
      if (node.parentId !== null) indexed.get(node.id)!.parent = indexed.get(node.parentId) ?? null;
    }

    const entries: IndexedEntry[] = [];
    const add = (type: SearchMatchType, nodeId: string, text: string, lower = text.toLowerCase()) =>
      entries.push({ type, nodeId, node: indexed.get(nodeId) ?? null, text, lower });

    if (doc.title.trim().length > 0) add('title', doc.rootId, doc.title);

    for (const node of nodes) {
      if (indexed.get(node.id)!.text.length > 0) add('node', node.id, node.text);
      if (node.note && node.note.trim().length > 0) add('note', node.id, node.note);
      for (const link of node.paperlessLinks) {
        const combined = [link.title, link.correspondent, link.documentType]
          .filter((part): part is string => typeof part === 'string' && part.trim().length > 0)
          .join(' · ');
        if (combined.length > 0) add('paperless', node.id, combined);
      }
    }

    for (const link of doc.crossLinks) {
      if (link.label.trim().length === 0) continue;
      const fromText = indexed.get(link.fromId)?.text ?? link.fromId;
      const toText = indexed.get(link.toId)?.text ?? link.toId;
      add(
        'crossLink',
        link.fromId,
        `${fromText} → ${toText}: ${link.label}`,
        `${link.label} ${fromText} ${toText}`.toLowerCase(),
      );
    }

    if (this.maps.get(doc.id)?.title !== doc.title) this.titleRanks = null;
    this.maps.set(doc.id, { id: doc.id, title: doc.title, updatedAt: doc.updatedAt, nodeCount: nodes.length, entries });
  }

  removeMap(mapId: string): void {
    this.maps.delete(mapId);
  }

  /** Newest first, like the list. Of equally good results from maps with the same title, the newest wins. */
  sortByDate(): void {
    const sorted = [...this.maps.values()].sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
    this.maps.clear();
    for (const map of sorted) this.maps.set(map.id, map);
  }

  getStats(): SearchRebuildStats {
    let indexedNodes = 0;
    for (const map of this.maps.values()) indexedNodes += map.nodeCount;
    return { indexedMaps: this.maps.size, indexedNodes };
  }

  private rankTitles(): Map<string, number> {
    if (this.titleRanks) return this.titleRanks;
    const titles = [...new Set([...this.maps.values()].map((map) => map.title))].sort((a, b) => a.localeCompare(b));
    const ranks = new Map<string, number>();
    let rank = 0;
    titles.forEach((title, i) => {
      // Different strings can be equal in the alphabet, e.g. ü as one or as two characters
      if (i > 0 && titles[i - 1]!.localeCompare(title) !== 0) rank += 1;
      ranks.set(title, rank);
    });
    this.titleRanks = ranks;
    return ranks;
  }

  search(query: string, limit = 50): SearchResultItem[] {
    const trimmed = query.trim().toLowerCase();
    const tokens = trimmed.split(/\s+/).filter((token) => token.length > 0);
    if (tokens.length === 0) return [];

    // One letter matches nearly everything, so everything costly waits until it is clear what is shown
    const ranks = this.rankTitles();
    const best = new BestMatches(limit);
    for (const map of this.maps.values()) {
      const titleRank = ranks.get(map.title)!;
      const seen = new Set<string>();
      for (const entry of map.entries) {
        const { lower, type } = entry;
        let firstPos = Infinity;
        for (const token of tokens) {
          const pos = lower.indexOf(token);
          if (pos === -1) {
            firstPos = -1;
            break;
          }
          if (pos < firstPos) firstPos = pos;
        }
        if (firstPos === -1) continue;

        // Only links can say the same twice at one node
        if (type === 'crossLink' || type === 'paperless') {
          const key = `${entry.nodeId}:${type}:${entry.text}`;
          if (seen.has(key)) continue;
          seen.add(key);
        }

        const exactBonus = lower === trimmed ? -10 : 0;
        const prefixBonus = firstPos === 0 ? -3 : 0;
        const score = PRIORITY[type] * 10 + exactBonus + prefixBonus + Math.min(firstPos, 50) * 0.01;
        best.add(score, titleRank, map, entry);
      }
    }

    return best.list.map(({ map, entry }) => ({
      mapId: map.id,
      mapTitle: map.title,
      nodeId: entry.nodeId,
      nodeText: entry.node?.text ?? (entry.type === 'title' ? map.title : entry.nodeId),
      matchType: entry.type,
      breadcrumb: breadcrumbOf(map, entry),
      snippet: buildSnippet(entry.text, tokens[0]!),
    }));
  }
}
