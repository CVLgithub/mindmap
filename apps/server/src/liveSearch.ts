import type { MindmapDocument } from '@mindmap/core';
import { NotFoundError, ValidationError } from './errors.js';
import { SearchIndex, type SearchRebuildStats, type SearchResultItem } from './searchIndex.js';

/** What FileSystemStorage offers about its maps. */
export interface MapSource {
  mapKeys(): Promise<Map<string, string>>;
  loadMap(id: string): Promise<{ doc: MindmapDocument; key: string | null }>;
  /** Waits until there is enough memory for reading the map. Has to be told when that is done. */
  enterToRead?(id: string): Promise<() => void>;
}

/** Changes from outside are looked for at most this often. */
const RECHECK_MS = 1000;

/**
 * Keeps the search index in step with the files. Saving only notes that a map has changed, the next search
 * brings the index up to date. Until then, and while that happens, the index stays complete: every map is
 * there either as it was or as it is.
 */
export class LiveSearch {
  private readonly index = new SearchIndex();
  /** Key of the file that was indexed, by folder. Null: read it again at the next check. */
  private readonly indexed = new Map<string, string | null>();
  /** Maps we have changed ourselves, with the number of the change. */
  private readonly changed = new Map<string, number>();
  private changes = 0;
  /** All changes up to this one are in the index. */
  private changesDone = 0;
  /** When the last complete check of all files began. */
  private checkedAt = -Infinity;
  private rebuilds = 0;
  private rebuildsDone = 0;
  private running: Promise<void> | null = null;
  private isClosed = false;

  constructor(
    private readonly source: MapSource,
    private readonly logError: (error: unknown) => void = () => {},
  ) {}

  /** Call after every change of a map, also after deleting it. */
  markChanged(id: string): void {
    this.changed.set(id, ++this.changes);
  }

  async search(query: string, limit?: number): Promise<SearchResultItem[]> {
    if (query.trim().length === 0) return [];
    try {
      await this.update();
    } catch (error) {
      // An older index is better than none, the next search tries again
      if (this.checkedAt === -Infinity) throw error;
      this.logError(error);
    }
    return this.index.search(query, limit);
  }

  /** Reads all maps again, whether they have changed or not. */
  async rebuild(): Promise<SearchRebuildStats> {
    const wanted = ++this.rebuilds;
    while (this.rebuildsDone < wanted) await this.run();
    return this.index.getStats();
  }

  /** Builds the index without anybody waiting for it. */
  buildInBackground(): void {
    this.update().catch((error: unknown) => {
      if (!this.isClosed) this.logError(error);
    });
  }

  /** Waits for a first build that is under way. It reads every map, so nobody else has to meanwhile. */
  async firstBuild(): Promise<void> {
    if (this.checkedAt === -Infinity) await this.running?.catch(() => {});
  }

  async close(): Promise<void> {
    this.isClosed = true;
    await this.running?.catch(() => {});
  }

  /** Afterwards the index has everything that was changed before the call. */
  private async update(): Promise<void> {
    const changes = this.changes;
    const latestCheck = performance.now() - RECHECK_MS;
    // A run that is already under way may have begun too early, then another one follows
    while (this.changesDone < changes || this.checkedAt < latestCheck) await this.run();
  }

  /** All who wait share one run. */
  private run(): Promise<void> {
    this.running ??= this.readChanges().finally(() => {
      this.running = null;
    });
    return this.running;
  }

  private async readChanges(): Promise<void> {
    const began = performance.now();
    const changes = this.changes;
    const { rebuilds } = this;
    const readAll = rebuilds > this.rebuildsDone;
    const isFirst = this.checkedAt === -Infinity;
    const isCheck = readAll || this.checkedAt < began - RECHECK_MS;

    const keys = isCheck ? await this.source.mapKeys() : null;
    const ids = new Set(this.changed.keys());
    for (const [id, key] of keys ?? []) {
      if (readAll || this.indexed.get(id) !== key) ids.add(id);
    }
    for (const id of ids) {
      // Reading a file lets other requests have their turn
      await this.readMap(id);
      if (this.isClosed) throw new Error('Search was closed.');
    }

    for (const [id, number] of this.changed) {
      if (number <= changes) this.changed.delete(id);
    }
    this.changesDone = changes;
    if (!keys) return;
    for (const id of this.indexed.keys()) {
      if (!keys.has(id) && !ids.has(id)) this.remove(id);
    }
    if (isFirst || readAll) this.index.sortByDate();
    this.rebuildsDone = rebuilds;
    this.checkedAt = began;
  }

  private async readMap(id: string): Promise<void> {
    const leave = await this.source.enterToRead?.(id);
    try {
      const { doc, key } = await this.source.loadMap(id);
      // A copied folder that still has the id of the original cannot be opened under it
      if (doc.id === id) this.index.upsertMap(doc);
      else this.index.removeMap(id);
      this.indexed.set(id, key);
    } catch (error) {
      if (error instanceof NotFoundError || error instanceof ValidationError) return this.remove(id);
      // Keeps what it had of this map
      this.indexed.set(id, null);
      this.logError(error);
    } finally {
      leave?.();
    }
  }

  private remove(id: string): void {
    this.index.removeMap(id);
    this.indexed.delete(id);
  }
}
