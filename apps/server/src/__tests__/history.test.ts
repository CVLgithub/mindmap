import { describe, expect, it } from 'vitest';
import { addChild, createMindmap, deleteNode, renameNode, toggleCollapse } from '@mindmap/core';
import { makeMap, seeded } from '../../bench/data.js';
import {
  countChanges,
  HISTORY_ALWAYS_KEPT,
  newestFirst,
  parseVersionId,
  REMOVAL_MIN_NODES,
  versionIdFor,
  versionsToDelete,
  type StoredVersion,
} from '../history.js';

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;
const START = Date.UTC(2026, 0, 5, 8, 0, 0);

const version = (at: number, beforeRemoval = false): StoredVersion => ({
  id: `v${at}`,
  at,
  revision: 1,
  seq: 0,
  beforeRemoval,
});

/** Behaves like the server: every save adds the version it replaces and thins out the rest. */
class Saves {
  kept: StoredVersion[] = [];
  readonly all: StoredVersion[] = [];
  private current = version(START);

  save(now: number, removes = false): void {
    const replaced = { ...this.current, beforeRemoval: removes };
    this.all.push(replaced);
    this.kept.push(replaced);
    const gone = versionsToDelete(this.kept, now);
    this.kept = this.kept.filter((v) => !gone.includes(v.id));
    this.current = version(now);
  }

  /** The version that was the current one at this time. */
  at(time: number): StoredVersion {
    return this.all.filter((v) => v.at <= time).pop()!;
  }
}

describe('versionsToDelete', () => {
  it('reaches back to yesterday after many quick saves', () => {
    const saves = new Saves();
    for (let i = 1; i <= 5; i++) saves.save(START + i * MINUTE);
    const nextDay = START + DAY;
    for (let i = 0; i < 200; i++) saves.save(nextDay + i * 5000);
    expect(saves.kept).toContain(saves.at(START + HOUR));
    expect(saves.kept.length).toBeLessThanOrEqual(HISTORY_ALWAYS_KEPT);
  });

  it('keeps the promised versions through weeks of work, and not more than about 80 files', () => {
    const saves = new Saves();
    let now = START;
    let most = 0;
    for (let day = 0; day < 40; day++) {
      for (let i = 0; i < 120; i++) {
        now = START + day * DAY + i * 4 * MINUTE;
        saves.save(now);
        most = Math.max(most, saves.kept.length);
      }
    }
    for (let i = 0; i < 12; i++) {
      const end = Math.floor(now / (10 * MINUTE)) * 10 * MINUTE - i * 10 * MINUTE;
      expect(saves.kept).toContain(saves.at(end));
    }
    for (let i = 0; i < 24; i++) {
      expect(saves.kept).toContain(saves.at(Math.floor(now / HOUR) * HOUR - i * HOUR));
    }
    for (let i = 0; i < 30; i++) {
      expect(saves.kept).toContain(saves.at(Math.floor(now / DAY) * DAY - i * DAY));
    }
    expect(saves.kept.slice(-10)).toEqual(saves.all.slice(-10));
    expect(most).toBeLessThanOrEqual(80);
  });

  it('keeps what a map was like before a long pause', () => {
    const saves = new Saves();
    saves.save(START + MINUTE);
    const later = START + 90 * DAY;
    for (let i = 0; i < 60; i++) saves.save(later + i * MINUTE);
    expect(saves.kept).toContain(saves.at(START + DAY));
  });

  it('keeps versions from before a deletion for 30 days, at most 20 of them', () => {
    const saves = new Saves();
    const isKept = (at: number) => saves.kept.some((v) => v.at === at);
    for (let i = 1; i <= 40; i++) saves.save(START + i * 7000, i === 20);
    const before = saves.all.find((v) => v.beforeRemoval)!;
    let now = START;
    for (let day = 1; day <= 29; day++) {
      for (let i = 0; i < 30; i++) saves.save((now = START + day * DAY + i * 9000));
      expect(isKept(before.at)).toBe(true);
    }
    for (let i = 0; i < 40; i++) saves.save((now = START + 31 * DAY + i * 9000));
    expect(isKept(before.at)).toBe(false);

    for (let i = 0; i < 60; i++) saves.save((now += 1000), true);
    expect(saves.kept.length).toBeLessThanOrEqual(HISTORY_ALWAYS_KEPT + 70);
    expect(saves.kept.filter((v) => v.beforeRemoval)).toHaveLength(20);
  });

  it('takes no more than one file from the 20 that were kept until now', () => {
    const old = Array.from({ length: 20 }, (_, i) => version(START + i * 1000));
    expect(versionsToDelete(old, START + HOUR)).toEqual([]);
    expect(versionsToDelete([...old, version(START + HOUR)], START + HOUR)).toHaveLength(1);
  });
});

describe('the order of versions', () => {
  const id = (revision: number, at: number, seq = 0) =>
    `rev-${String(revision).padStart(6, '0')}-${at}-${String(seq).padStart(4, '0')}-ab12`;
  const stored = (ids: string[]) => ids.map((one) => parseVersionId(one)!);

  it('goes by time, also when the revision starts over', () => {
    const ids = [id(39, START), id(40, START + 1000), id(6, START + 2000), id(7, START + 3000)];
    expect(newestFirst([...ids].sort())).toEqual([...ids].reverse());
  });

  it('goes by revision and number within a millisecond, and puts other files last', () => {
    const ids = [id(2, START, 9), id(3, START, 1), id(3, START, 2)];
    expect(newestFirst(['zzz', ...ids, 'eigene'])).toEqual([...[...ids].reverse(), 'zzz', 'eigene']);
  });

  it('thins out the old ones and not the new ones after the revision has started over', () => {
    const old = Array.from({ length: 30 }, (_, i) => id(21 + i, START + i * 1000));
    const fresh = Array.from({ length: 8 }, (_, i) => id(6 + i, START + HOUR + i * 1000));
    const gone = versionsToDelete(stored([...old, ...fresh].sort()), START + HOUR + 8000);
    expect(gone.filter((one) => fresh.includes(one))).toEqual([]);
    expect(gone.length).toBeGreaterThan(0);
  });

  it('keeps everything from the future and thins out the rest when the clock was set back', () => {
    const before = Array.from({ length: 30 }, (_, i) => version(START + 2 * DAY + i * DAY));
    let kept = before;
    for (let i = 0; i < 40; i++) {
      const now = START + i * 1000;
      const created = version(now - 1000);
      kept = [...kept, created];
      const gone = versionsToDelete(kept, now, created.id);
      expect(gone).not.toContain(created.id);
      kept = kept.filter((one) => !gone.includes(one.id));
    }
    expect(kept).toEqual(expect.arrayContaining(before));
    // 10 of them, and the one from the start of the hour
    expect(kept.length).toBe(before.length + 11);
  });

  it('never deletes the version that was just added, even if it says it is old', () => {
    const others = Array.from({ length: 30 }, (_, i) => version(START + i * 1000));
    const created = version(START + 500);
    expect(versionsToDelete([...others, created], START + HOUR)).toContain(created.id);
    expect(versionsToDelete([...others, created], START + HOUR, created.id)).not.toContain(created.id);
  });
});

describe('version ids', () => {
  const doc = { ...createMindmap({ id: 'm', title: 'M' }), updatedAt: '2026-01-05T08:00:00.000Z' };

  it('contain the time the version was saved, and whether nodes were deleted after it', () => {
    let full = doc;
    for (const text of ['a', 'b', 'c']) full = addChild(full, full.rootId, text, { id: text }).doc;
    full = { ...full, updatedAt: doc.updatedAt };
    expect(versionIdFor(full, doc, 7, 'ab12')).toBe('rev-000001-1767600000000-0007-ab12-del');
    expect(parseVersionId('rev-000001-1767600000000-0007-ab12-del')).toEqual({
      id: 'rev-000001-1767600000000-0007-ab12-del',
      at: START,
      revision: 1,
      seq: 7,
      beforeRemoval: true,
    });
    const id = versionIdFor(full, deleteNode(full, 'a'), 7, 'ab12');
    expect(parseVersionId(id)?.beforeRemoval).toBe(false);
  });

  it('marks deletions of any kind like the full comparison does, and nothing else', () => {
    const marks = new Set<boolean>();
    for (let seed = 1; seed <= 200; seed++) {
      const random = seeded(seed);
      const before = makeMap(random, 'm', 12, START);
      const after = structuredClone(before);
      for (const id of Object.keys(before.nodes)) {
        const what = random();
        if (what < 0.2) delete after.nodes[id];
        else if (what < 0.6) after.nodes[id]!.text += ' geändert';
        else if (what < 0.7) after.nodes[`neu-${id}`] = { ...after.nodes[id]!, id: `neu-${id}` };
      }
      const isMarked = versionIdFor(before, after, 7, 'ab12').endsWith('-del');
      expect(isMarked).toBe(countChanges(before, after).removed >= REMOVAL_MIN_NODES);
      expect(isMarked).toBe(Object.keys(before.nodes).filter((id) => !(id in after.nodes)).length >= 3);
      marks.add(isMarked);
    }
    expect(marks.size).toBe(2);
  });

  it('leaves files with other names alone', () => {
    expect(parseVersionId('meine-sicherung')).toBeNull();
  });
});

describe('countChanges', () => {
  it('counts what the user did, not collapsing', () => {
    const base = addChild(createMindmap({ id: 'm', title: 'M' }), 'root', 'a', { id: 'a' }).doc;
    const other = addChild(renameNode(base, 'a', 'b'), 'a', 'neu', { id: 'n' }).doc;
    expect(countChanges(base, other)).toEqual({ removed: 0, added: 1, changed: 1 });
    expect(countChanges(other, base)).toEqual({ removed: 1, added: 0, changed: 1 });
    expect(countChanges(other, toggleCollapse(other, 'a'))).toEqual({ removed: 0, added: 0, changed: 0 });
  });
});
