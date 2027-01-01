import { renameNode, setMapTitle, setNodeNote, type MindmapDocument } from '@mindmap/core';
import { retitle } from './nodeText';
import { listKeys, safeGet, safeRemove, safeSet, setMakingRoom } from './storage';
import type { Tabs } from './tabs';

/** `mindmap:draft:<tab>:<n>`, one for each field that was opened. */
const PREFIX = 'mindmap:draft:';

/** What is typed into a field that is still open. Much smaller than the map, so it is stored again and again. */
export interface OpenDraft {
  mapId: string;
  field: 'text' | 'note' | 'title';
  /** null for the title. */
  nodeId: string | null;
  /** What the map has in this place. */
  before: string;
  text: string;
}

/** A draft that no open field belongs to any more. */
export interface LeftDraft {
  key: string;
  draft: OpenDraft;
}

type Place = Pick<OpenDraft, 'field' | 'nodeId'>;

/** What the map has in this field, null if there is no such node. */
export function valueOf(doc: MindmapDocument, { field, nodeId }: Place): string | null {
  if (field === 'title') return doc.title;
  const node = nodeId === null ? undefined : doc.nodes[nodeId];
  if (!node) return null;
  return field === 'note' ? node.note ?? '' : node.text;
}

/**
 * Puts a draft into the map it was written for. Returns null if it does not fit any more, because the node is
 * gone or has another text by now. Nothing is changed if the map has the text already.
 */
export function withDraft(doc: MindmapDocument, draft: OpenDraft): MindmapDocument | null {
  const { nodeId, field, before, text } = draft;
  const current = valueOf(doc, draft);
  // The title cannot be empty, and is stored without spaces around it
  if (current === text || (field === 'title' && current === (text.trim() || before))) return doc;
  if (current !== before) return null;
  if (field === 'title') return retitle(doc, text);
  if (field === 'note') return setNodeNote(doc, nodeId!, text);
  const next = renameNode(doc, nodeId!, text, { syncRootTitle: false });
  // As openEdit does it
  return nodeId === doc.rootId && before === doc.title && text.trim() ? setMapTitle(next, text.trim()) : next;
}

/** Each tab writes its own. What a tab that crashed has left behind goes to the next one. */
export class OpenDrafts {
  private current: string | null = null;
  /** Their text is in the map, but the map is not stored yet. */
  private finished: string[] = [];
  private counter = 0;

  constructor(private readonly tabs: Tabs) {}

  /** Returns false if there is no room for it. */
  keep(draft: OpenDraft): boolean {
    this.current ??= this.newKey();
    return setMakingRoom(this.current, JSON.stringify(draft));
  }

  /** The field was left, and its text is in the map. */
  finish(): void {
    if (this.current !== null) this.finished.push(this.current);
    this.current = null;
  }

  /** Call when all maps are stored on this device or on the server. */
  clearFinished(): void {
    for (const key of this.finished) safeRemove(key);
    this.finished = [];
  }

  remove({ key }: LeftDraft): void {
    safeRemove(key);
  }

  /** What was being written when this page was closed without a warning, or another tab. */
  async left(): Promise<LeftDraft[]> {
    const others = this.keys().filter(({ tab }) => tab !== this.tabs.id);
    if (others.length > 0) {
      const closed = await this.tabs.closed([...new Set(others.map(({ tab }) => tab))]);
      await this.tabs.exclusively(() => {
        for (const { key, tab } of others) if (closed.has(tab)) this.take(key);
      });
    }
    return this.keys().flatMap(({ key, tab }) => {
      if (tab !== this.tabs.id || key === this.current || this.finished.includes(key)) return [];
      const draft = read(key);
      if (!draft) safeRemove(key);
      return draft ? [{ key, draft }] : [];
    });
  }

  private keys(): Array<{ key: string; tab: string }> {
    return listKeys(PREFIX).map((ending) => ({ key: `${PREFIX}${ending}`, tab: ending.split(':')[0] ?? '' }));
  }

  private newKey(): string {
    this.counter += 1;
    return `${PREFIX}${this.tabs.id}:${Date.now().toString(36)}-${this.counter}`;
  }

  private take(key: string): void {
    const raw = safeGet(key);
    if (raw === null) return;
    const own = this.newKey();
    safeRemove(key);
    if (!setMakingRoom(own, raw)) safeSet(key, raw);
  }
}

function read(key: string): OpenDraft | null {
  try {
    const draft = JSON.parse(safeGet(key) ?? 'null') as Partial<OpenDraft> | null;
    const isComplete =
      typeof draft?.mapId === 'string' &&
      typeof draft.before === 'string' &&
      typeof draft.text === 'string' &&
      (draft.field === 'title' || ((draft.field === 'text' || draft.field === 'note') && typeof draft.nodeId === 'string'));
    return isComplete ? (draft as OpenDraft) : null;
  } catch {
    return null;
  }
}
