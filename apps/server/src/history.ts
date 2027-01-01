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
  /** The next save deleted at least REMOVAL_MIN_NODES nodes. */
  beforeRemoval: boolean;
}

/**
 * Which versions to delete (FORMAT.md §5), oldest first. `versions` are sorted from old to new. For
 * every period the version that was the current one at its end stays, even if it is much older. All
 * periods end on the clock, so a version kept for an hour is still there when only days count.
 */
export function versionsToDelete(versions: StoredVersion[], now: number): string[] {
  const keep = new Set(versions.slice(-NEWEST_KEPT));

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

/** What the user sees of a node, apart from where it is and whether it is collapsed. */
const contentOf = (node: MindmapNode): string =>
  JSON.stringify([
    node.text,
    node.note ?? '',
    node.color,
    node.task,
    node.parentId,
    node.attachments,
    node.paperlessLinks,
  ]);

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
      return other && contentOf(other) !== contentOf(node);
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

/** Null for a file with another name. It is not ours, so it is never deleted. */
export function parseVersionId(id: string): StoredVersion | null {
  const match = VERSION_ID.exec(id);
  return match ? { id, at: Number(match[2]), beforeRemoval: match[5] !== undefined } : null;
}
