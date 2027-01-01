import type { BigIntStats } from 'node:fs';
import * as fs from 'node:fs/promises';

/**
 * Remembers what was worked out from files that anybody may change at any time (FORMAT.md). A file counts
 * as unchanged only if all of its key is the same: replacing it changes the inode, and ctime also moves when
 * somebody sets mtime back.
 */
export function fileKey(stat: BigIntStats): string {
  return `${stat.dev}:${stat.ino}:${stat.size}:${stat.mtimeNs}:${stat.ctimeNs}`;
}

/** Null if there is no such file. */
export async function keyOfFile(filePath: string): Promise<string | null> {
  const stat = await fs.stat(filePath, { bigint: true }).catch(() => null);
  return stat && fileKey(stat);
}

/** Until this long after a change, another one could get the same time and would not be noticed. */
const SETTLED_MS = 100;
const SECOND_NS = 1_000_000_000n;

/** `now` has to be from before `stat`. */
export function isSettled(stat: BigIntStats, now: number): boolean {
  const hasFineTimes = stat.mtimeNs % SECOND_NS !== 0n || stat.ctimeNs % SECOND_NS !== 0n;
  return hasFineTimes && now - Number(stat.ctimeMs) >= SETTLED_MS;
}

export interface FileContent {
  raw: Buffer;
  /** Belongs to `raw`. */
  stat: BigIntStats;
  /** Null if what was read must not be remembered. */
  key: string | null;
}

const READ_ATTEMPTS = 3;

interface ReadOptions {
  /** What was read is also safe on disk afterwards. */
  sync?: boolean;
  /** Is asked before reading. If it says yes, only the key comes back. */
  isKnown?: (key: string) => boolean;
}

/** Reads a file together with its key. */
export async function readWithKey(filePath: string, options?: { sync?: boolean }): Promise<FileContent>;
export async function readWithKey(filePath: string, options: ReadOptions): Promise<FileContent | { raw: null; key: string }>;
export async function readWithKey(
  filePath: string,
  options: ReadOptions = {},
): Promise<FileContent | { raw: null; key: string }> {
  for (let attempt = 1; ; attempt++) {
    const handle = await fs.open(filePath, 'r');
    try {
      const now = Date.now();
      const stat = await handle.stat({ bigint: true });
      if (options.isKnown?.(fileKey(stat))) return { raw: null, key: fileKey(stat) };
      const raw = await handle.readFile();
      if (options.sync) await handle.sync();
      const isSame = fileKey(await handle.stat({ bigint: true })) === fileKey(stat);
      if (isSame || attempt === READ_ATTEMPTS) {
        return { raw, stat, key: isSame && isSettled(stat, now) ? fileKey(stat) : null };
      }
    } finally {
      await handle.close();
    }
  }
}

export interface Reading<T> {
  /** Does nothing if the entry was dropped since the reading began. */
  store(key: string | null, value: T): void;
  end(): void;
}

/** One value per name, valid as long as the file behind it has the same key. */
export class FileCache<T> {
  private readonly entries = new Map<string, { key: string; value: T }>();
  private readonly readings = new Map<string, Set<{ isOutdated: boolean }>>();

  get size(): number {
    return this.entries.size;
  }

  get(name: string, key: string): T | undefined {
    const entry = this.entries.get(name);
    return entry?.key === key ? entry.value : undefined;
  }

  /** Call before reading the file, and end() in any case. */
  startReading(name: string): Reading<T> {
    const state = { isOutdated: false };
    const readings = this.readings.get(name) ?? new Set();
    this.readings.set(name, readings.add(state));
    return {
      store: (key, value) => {
        if (key !== null && !state.isOutdated) this.entries.set(name, { key, value });
      },
      end: () => {
        readings.delete(state);
        if (readings.size === 0 && this.readings.get(name) === readings) this.readings.delete(name);
      },
    };
  }

  /** Before we change a file ourselves. */
  drop(name: string): void {
    this.entries.delete(name);
    for (const state of this.readings.get(name) ?? []) state.isOutdated = true;
  }

  /** Forgets everything that no longer exists. */
  keepOnly(names: { has(name: string): boolean }): void {
    for (const name of this.entries.keys()) {
      if (!names.has(name)) this.entries.delete(name);
    }
  }
}

/** Like Promise.all over `run`, but with at most `limit` at the same time. */
export async function inParallel<T, R>(items: T[], limit: number, run: (item: T) => R | Promise<R>): Promise<R[]> {
  const results = new Array<R>(items.length);
  let next = 0;
  const work = async () => {
    while (next < items.length) {
      const i = next++;
      results[i] = await run(items[i]!);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, work));
  return results;
}

/** Lets everybody else who is waiting have their turn first. */
export const nextTurn = (): Promise<void> => new Promise((resolve) => setImmediate(resolve));
