import { renameNode, type MindmapDocument } from '@mindmap/core';
import { ApiConflictError, ApiError, ApiNetworkError } from '../../api/client';
import type { Tabs } from '../tabs';

export const text = (doc: MindmapDocument) => doc.nodes[doc.rootId]!.text;
export const write = (doc: MindmapDocument, value: string) => renameNode(doc, doc.rootId, value);

/** Behaves like the server: checks the revision, counts it up, can be slow, offline or lose answers. */
export class FakeServer {
  readonly maps = new Map<string, MindmapDocument>();
  readonly received: string[] = [];
  /** Of these, the ones that were sent so that they outlive the page. */
  readonly keptAlive: string[] = [];
  offline = false;
  /** How long an answer takes. */
  answerMs = 0;
  loseNextAnswer = false;
  /** The save works, but the answer is of no use. */
  garbleNextAnswer = false;
  /** Ids a crash has left without a map: they are taken, but there is nothing to load (older servers). */
  readonly halfFolders = new Set<string>();
  /** While set, every save fails with it. */
  error: Error | null = null;
  /** While set, answers wait until release() is called. */
  private gate: { promise: Promise<void>; open: () => void } | null = null;

  add(doc: MindmapDocument): MindmapDocument {
    this.maps.set(doc.id, doc);
    return doc;
  }

  hold(): void {
    let open = () => {};
    const promise = new Promise<void>((resolve) => (open = resolve));
    this.gate = { promise, open };
  }

  release(): void {
    this.gate?.open();
    this.gate = null;
  }

  save = async (
    id: string,
    doc: MindmapDocument,
    expected: number,
    options: { keepalive: boolean; expectedCreatedAt?: string } = { keepalive: false },
  ): Promise<MindmapDocument> => {
    if (this.offline) throw new ApiNetworkError();
    if (options.keepalive) this.keptAlive.push(text(doc));
    this.received.push(text(doc));
    if (this.error) throw this.error;
    const gate = this.gate;
    const answer = this.apply(id, doc, expected, options.expectedCreatedAt);
    if (gate) await gate.promise;
    if (this.answerMs > 0) await new Promise((resolve) => setTimeout(resolve, this.answerMs));
    if (this.loseNextAnswer) {
      this.loseNextAnswer = false;
      throw new ApiNetworkError();
    }
    if (this.garbleNextAnswer) {
      this.garbleNextAnswer = false;
      throw new ApiError(200, 'unexpected_answer', 'not this map');
    }
    if (answer instanceof Error) throw answer;
    return answer;
  };

  create = async (doc: MindmapDocument): Promise<MindmapDocument> => {
    if (this.offline) throw new ApiNetworkError();
    this.received.push(`neu: ${text(doc)}`);
    if (this.maps.has(doc.id) || this.halfFolders.has(doc.id)) throw new ApiError(409, 'already_exists', 'exists');
    const created = this.add({ ...doc, revision: 1 });
    if (this.loseNextAnswer) {
      this.loseNextAnswer = false;
      throw new ApiNetworkError();
    }
    return created;
  };

  load = async (id: string): Promise<MindmapDocument> => {
    if (this.offline) throw new ApiNetworkError();
    const doc = this.maps.get(id);
    if (!doc) throw new ApiError(404, 'not_found', 'gone');
    return doc;
  };

  private apply(
    id: string,
    doc: MindmapDocument,
    expected: number,
    createdAt = this.maps.get(id)!.createdAt,
  ): MindmapDocument | Error {
    const current = this.maps.get(id)!;
    if (current.revision !== expected || current.createdAt !== createdAt) {
      return new ApiConflictError(current, current.revision, expected);
    }
    const next = JSON.parse(
      JSON.stringify({ ...doc, revision: expected + 1, updatedAt: new Date().toISOString() }),
    ) as MindmapDocument;
    this.maps.set(id, next);
    return next;
  }

  text(id = 'm'): string {
    return text(this.maps.get(id)!);
  }
}

/** localStorage with a limit, counted in characters like in browsers. */
export class LimitedStorage {
  readonly items = new Map<string, string>();
  limit = Infinity;
  get length(): number {
    return this.items.size;
  }
  key(index: number): string | null {
    return [...this.items.keys()][index] ?? null;
  }
  getItem(key: string): string | null {
    return this.items.get(key) ?? null;
  }
  setItem(key: string, value: string): void {
    if (this.used() - (this.items.get(key)?.length ?? 0) + value.length > this.limit) {
      throw new DOMException('full', 'QuotaExceededError');
    }
    this.items.set(key, value);
  }
  removeItem(key: string): void {
    this.items.delete(key);
  }
  used(): number {
    return [...this.items.values()].reduce((sum, value) => sum + value.length, 0);
  }
}

/** The tabs of one browser. */
export class FakeBrowser {
  readonly open = new Set<string>();
  /** Open, but without an answer if somebody asks. */
  readonly asleep = new Set<string>();

  private readonly pages = new Map<string, object>();

  /** The same id again is a reload. */
  tab(id: string): Tabs {
    const page = {};
    this.open.add(id);
    this.pages.set(id, page);
    return {
      id,
      closed: async (ids) => {
        await Promise.resolve();
        // The code of a closed page does not go on
        if (!this.open.has(id) || this.pages.get(id) !== page) return new Promise(() => {});
        return new Set(ids.filter((other) => !this.open.has(other) || this.asleep.has(other)));
      },
      exclusively: async (fn) => fn(),
    };
  }
}

/** Always the same numbers for the same seed (mulberry32). */
export function seeded(seed: number): () => number {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
