import { generateId } from './ids.js';
import type { CrossLink, NodeColorId } from './types.js';

/**
 * Cross links of a map that is being imported, at most one between two nodes, as when drawing them. Other
 * programs allow more, and so did our own earlier versions: those are left out instead of refusing the file.
 */
export class LinkCollector {
  readonly links: CrossLink[] = [];
  private readonly pairs = new Set<string>();

  /** Returns false if the nodes are connected already, in whatever direction. */
  add(fromId: string, toId: string, label: string, color: NodeColorId | null): boolean {
    // No id contains a space
    const pair = fromId < toId ? `${fromId} ${toId}` : `${toId} ${fromId}`;
    if (this.pairs.has(pair)) return false;
    this.pairs.add(pair);
    this.links.push({ id: generateId('link'), fromId, toId, label, color });
    return true;
  }
}
