import type { MindmapDocument, MindmapNode } from '@mindmap/core';

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

/** Up to this number nothing is thinned out. */
export const HISTORY_ALWAYS_KEPT = 20;
const NEWEST_KEPT = 10;
/** One version for the end of each of these periods, the last `count` of them. */
const PERIODS = [
  { length: 10 * MINUTE, count: 12 },
  { length: HOUR, count: 24 },
  { length: DAY, count: 30 },
];
/** Versions from just before several nodes were deleted, for finding a lost branch again. */
export const REMOVAL_MIN_NODES = 3;
const REMOVALS_KEPT = 20;
const REMOVALS_KEPT_FOR = 30 * DAY;

export interface StoredVersion {
  id: string;
  /** When this version was saved. */
  at: number;
  revision: number;
  seq: number;
  /** The next save deleted at least REMOVAL_MIN_NODES nodes. */
  beforeRemoval: boolean;
}

/**
 * From old to new. Not by revision: it starts over when somebody puts an old file in the place of the map. The
 * revision and the running number only decide between versions of the same millisecond.
 */
export const byAge = (a: StoredVersion, b: StoredVersion): number =>
  a.at - b.at || a.revision - b.revision || a.seq - b.seq || (a.id < b.id ? -1 : 1);

/**
 * Which versions to delete (FORMAT.md §5), oldest first. For every period the version that was the current one
 * at its end stays, even if it is much older. All periods end on the clock, so a version kept for an hour is
 * still there when only days count. Versions from the future stay until the clock has caught up, otherwise
 * setting it back would cost most of the history. `created` is the version that was just added, it always stays.
 */
export function versionsToDelete(stored: StoredVersion[], now: number, created?: string): string[] {
  const versions = [...stored].sort(byAge);
  const keep = new Set(versions.filter((version) => version.id === created || version.at > now));
  versions
    .filter((version) => version.at <= now)
    .slice(-NEWEST_KEPT)
    .forEach((version) => keep.add(version));

  for (const { length, count } of PERIODS) {
    const latestEnd = Math.floor(now / length) * length;
    for (let i = 0; i < count; i++) {
      const end = latestEnd - i * length;
      const current = versions.filter((version) => version.at <= end).pop();
      if (current) keep.add(current);
    }
  }

  versions
    .filter((version, i) => {
      const replacedAt = versions[i + 1]?.at ?? now;
      return version.beforeRemoval && now - replacedAt <= REMOVALS_KEPT_FOR;
    })
    .slice(-REMOVALS_KEPT)
    .forEach((version) => keep.add(version));

  return versions
    .filter((version) => !keep.has(version))
    .slice(0, Math.max(0, versions.length - HISTORY_ALWAYS_KEPT))
    .map((version) => version.id);
}

export interface VersionChanges {
  removed: number;
  added: number;
  changed: number;
}

/** Most nodes have none of these, and writing them as text is what takes long. */
const isSame = (a: unknown, b: unknown): boolean =>
  a === b ||
  (Array.isArray(a) && Array.isArray(b) && a.length === 0 && b.length === 0) ||
  JSON.stringify(a) === JSON.stringify(b);

/** Whether the user sees the same, apart from where the node is and whether it is collapsed. */
const isSameContent = (a: MindmapNode, b: MindmapNode): boolean =>
  a.text === b.text &&
  (a.note ?? '') === (b.note ?? '') &&
  a.color === b.color &&
  a.parentId === b.parentId &&
  isSame(a.task, b.task) &&
  isSame(a.attachments, b.attachments) &&
  isSame(a.paperlessLinks, b.paperlessLinks);

/** By the ID in the node, not its key, they could differ in a file from outside. */
const countRemoved = (from: MindmapDocument, to: MindmapDocument): number =>
  Object.values(from.nodes).filter((node) => !to.nodes[node.id]).length;

export function countChanges(from: MindmapDocument, to: MindmapDocument): VersionChanges {
  const before = Object.values(from.nodes);
  return {
    removed: countRemoved(from, to),
    added: Object.keys(to.nodes).filter((id) => !from.nodes[id]).length,
    changed: before.filter((node) => {
      const other = to.nodes[node.id];
      return other && !isSameContent(other, node);
    }).length,
  };
}

const VERSION_ID = /^rev-(\d+)-(\d+)-(\d+)-([0-9a-f]+)(-del)?$/;

/** The time in the name is the one the version was saved at. Up to 2026 it was the one it was replaced at. */
export function versionIdFor(doc: MindmapDocument, next: MindmapDocument, seq: number, rand: string): string {
  const savedAt = Date.parse(doc.updatedAt);
  const at = Number.isFinite(savedAt) && savedAt > 0 ? savedAt : Date.now();
  const suffix = countRemoved(doc, next) >= REMOVAL_MIN_NODES ? '-del' : '';
  return `rev-${String(doc.revision).padStart(6, '0')}-${String(at).padStart(13, '0')}-${String(seq).padStart(4, '0')}-${rand}${suffix}`;
}

/** Newest first, for the list. Files with another name come last. */
export function newestFirst(ids: string[]): string[] {
  const versions = ids.map(parseVersionId).filter((version) => version !== null);
  const known = new Set(versions.map(({ id }) => id));
  const others = ids.filter((id) => !known.has(id)).sort().reverse();
  return [...versions.sort(byAge).reverse().map(({ id }) => id), ...others];
}

/** Null for a file with another name. It is not ours, so it is never deleted. */
export function parseVersionId(id: string): StoredVersion | null {
  const match = VERSION_ID.exec(id);
  if (!match) return null;
  return {
    id,
    at: Number(match[2]),
    revision: Number(match[1]),
    seq: Number(match[3]),
    beforeRemoval: match[5] !== undefined,
  };
}
