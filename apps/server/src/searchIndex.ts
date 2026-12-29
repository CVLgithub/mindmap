import type { MindmapDocument, MindmapNode } from '@mindmap/core';
import type { FileSystemStorage } from './storage.js';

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

interface IndexedEntry {
  mapId: string;
  mapTitle: string;
  nodeId: string;
  nodeText: string;
  matchType: SearchMatchType;
  breadcrumb: string[];
  searchableText: string;
  searchableLower: string;
  priority: number;
}

function cleanSingleLine(text: string): string {
  return text.replace(/\s+/g, ' ').trim();
}

function buildBreadcrumb(doc: MindmapDocument, nodeId: string): string[] {
  const path: string[] = [];
  let currentId: string | null = nodeId;
  const visited = new Set<string>();

  while (currentId !== null && !visited.has(currentId)) {
    visited.add(currentId);
    const node: MindmapNode | undefined = doc.nodes[currentId];
    if (!node) break;
    path.push(cleanSingleLine(node.text));
    currentId = node.parentId;
  }

  return path.reverse();
}

function buildSnippet(text: string, firstToken: string, maxLen = 140): string {
  const cleaned = cleanSingleLine(text);
  if (cleaned.length <= maxLen) {
    return cleaned;
  }

  const lower = cleaned.toLowerCase();
  const idx = firstToken.length > 0 ? lower.indexOf(firstToken) : 0;
  if (idx === -1) {
    return `${cleaned.slice(0, maxLen - 1)}…`;
  }

  const half = Math.floor(maxLen / 2);
  const start = Math.max(0, idx - half);
  const end = Math.min(cleaned.length, start + maxLen);
  const prefix = start > 0 ? '…' : '';
  const suffix = end < cleaned.length ? '…' : '';
  return `${prefix}${cleaned.slice(start, end)}${suffix}`;
}

/**
 * Pure in-memory global search index across all mindmaps.
 * No database — built from `daten/*\/map.json` and rebuildable at any time.
 */
export class SearchIndex {
  private readonly entriesByMap = new Map<string, IndexedEntry[]>();
  private readonly nodeCountByMap = new Map<string, number>();

  async rebuild(storage: FileSystemStorage): Promise<SearchRebuildStats> {
    this.entriesByMap.clear();
    this.nodeCountByMap.clear();

    const summaries = await storage.listMaps();
    let indexedMaps = 0;
    let indexedNodes = 0;

    for (const summary of summaries) {
      try {
        const doc = await storage.getMap(summary.id);
        this.upsertMap(doc);
        indexedMaps += 1;
        indexedNodes += Object.keys(doc.nodes).length;
      } catch {
        // Skip unreadable maps during rebuild
      }
    }

    return { indexedMaps, indexedNodes };
  }

  upsertMap(doc: MindmapDocument): void {
    const entries: IndexedEntry[] = [];
    const rootNode = doc.nodes[doc.rootId];
    const rootText = rootNode ? cleanSingleLine(rootNode.text) : doc.title;

    // 1. Map title
    if (doc.title.trim().length > 0) {
      entries.push({
        mapId: doc.id,
        mapTitle: doc.title,
        nodeId: doc.rootId,
        nodeText: rootText,
        matchType: 'title',
        breadcrumb: [doc.title],
        searchableText: doc.title,
        searchableLower: doc.title.toLowerCase(),
        priority: 0,
      });
    }

    // 2. Nodes: text, notes, paperless links
    for (const node of Object.values(doc.nodes)) {
      const nodeText = cleanSingleLine(node.text);
      const breadcrumb = buildBreadcrumb(doc, node.id);

      if (nodeText.length > 0) {
        entries.push({
          mapId: doc.id,
          mapTitle: doc.title,
          nodeId: node.id,
          nodeText,
          matchType: 'node',
          breadcrumb,
          searchableText: node.text,
          searchableLower: node.text.toLowerCase(),
          priority: 1,
        });
      }

      if (node.note && node.note.trim().length > 0) {
        entries.push({
          mapId: doc.id,
          mapTitle: doc.title,
          nodeId: node.id,
          nodeText,
          matchType: 'note',
          breadcrumb,
          searchableText: node.note,
          searchableLower: node.note.toLowerCase(),
          priority: 2,
        });
      }

      for (const link of node.paperlessLinks) {
        const combined = [link.title, link.correspondent, link.documentType]
          .filter((part): part is string => typeof part === 'string' && part.trim().length > 0)
          .join(' · ');
        if (combined.length > 0) {
          entries.push({
            mapId: doc.id,
            mapTitle: doc.title,
            nodeId: node.id,
            nodeText,
            matchType: 'paperless',
            breadcrumb,
            searchableText: combined,
            searchableLower: combined.toLowerCase(),
            priority: 3,
          });
        }
      }
    }

    // 3. Cross-links
    for (const link of doc.crossLinks) {
      if (link.label.trim().length === 0) continue;
      const fromNode = doc.nodes[link.fromId];
      const toNode = doc.nodes[link.toId];
      const fromText = fromNode ? cleanSingleLine(fromNode.text) : link.fromId;
      const toText = toNode ? cleanSingleLine(toNode.text) : link.toId;
      const display = `${fromText} → ${toText}: ${link.label}`;
      entries.push({
        mapId: doc.id,
        mapTitle: doc.title,
        nodeId: link.fromId,
        nodeText: fromText,
        matchType: 'crossLink',
        breadcrumb: buildBreadcrumb(doc, link.fromId),
        searchableText: display,
        searchableLower: `${link.label} ${fromText} ${toText}`.toLowerCase(),
        priority: 3,
      });
    }

    this.entriesByMap.set(doc.id, entries);
    this.nodeCountByMap.set(doc.id, Object.keys(doc.nodes).length);
  }

  removeMap(mapId: string): void {
    this.entriesByMap.delete(mapId);
    this.nodeCountByMap.delete(mapId);
  }

  getStats(): SearchRebuildStats {
    let indexedNodes = 0;
    for (const count of this.nodeCountByMap.values()) {
      indexedNodes += count;
    }
    return {
      indexedMaps: this.entriesByMap.size,
      indexedNodes,
    };
  }

  search(query: string, limit = 50): SearchResultItem[] {
    const trimmed = query.trim().toLowerCase();
    if (trimmed.length === 0) {
      return [];
    }

    const tokens = trimmed.split(/\s+/).filter((t) => t.length > 0);
    if (tokens.length === 0) {
      return [];
    }

    const matches: Array<{ score: number; item: SearchResultItem }> = [];
    const seen = new Set<string>();

    for (const entries of this.entriesByMap.values()) {
      for (const entry of entries) {
        let allMatch = true;
        let firstPos = Infinity;
        for (const token of tokens) {
          const pos = entry.searchableLower.indexOf(token);
          if (pos === -1) {
            allMatch = false;
            break;
          }
          if (pos < firstPos) firstPos = pos;
        }
        if (!allMatch) continue;

        const dedupeKey = `${entry.mapId}:${entry.nodeId}:${entry.matchType}:${entry.searchableText}`;
        if (seen.has(dedupeKey)) continue;
        seen.add(dedupeKey);

        const exactBonus = entry.searchableLower === trimmed ? -10 : 0;
        const prefixBonus = firstPos === 0 ? -3 : 0;
        const score = entry.priority * 10 + exactBonus + prefixBonus + Math.min(firstPos, 50) * 0.01;

        matches.push({
          score,
          item: {
            mapId: entry.mapId,
            mapTitle: entry.mapTitle,
            nodeId: entry.nodeId,
            nodeText: entry.nodeText,
            matchType: entry.matchType,
            breadcrumb: entry.breadcrumb,
            snippet: buildSnippet(entry.searchableText, tokens[0]!),
          },
        });
      }
    }

    matches.sort((a, b) => a.score - b.score || a.item.mapTitle.localeCompare(b.item.mapTitle));
    return matches.slice(0, limit).map((m) => m.item);
  }
}
