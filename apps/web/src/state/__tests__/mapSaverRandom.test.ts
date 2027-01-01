import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { createMindmap, renameNode, type MindmapDocument } from '@mindmap/core';
import { ApiConflictError, ApiError, ApiNetworkError } from '../../api/client';
import { MapSaver, type PendingStore } from '../mapSaver';
import type { PendingSaveEntry } from '../storage';

/** More with MINDMAP_SAVER_RUNS. */
const RUNS = Number(process.env.MINDMAP_SAVER_RUNS ?? 400);
const STEPS = 40;

/** Always the same numbers for the same seed (mulberry32). */
function seeded(seed: number): () => number {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const text = (doc: MindmapDocument) => doc.nodes[doc.rootId]!.text;
const write = (doc: MindmapDocument, value: string) => renameNode(doc, doc.rootId, value);
const later = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

/** What happened, over all runs: proves that the interesting cases really come up. */
const seen: Record<string, number> = {};
const count = (what: string) => (seen[what] = (seen[what] ?? 0) + 1);

async function run(seed: number): Promise<void> {
  const random = seeded(seed);
  const pick = <T>(values: readonly T[]): T => values[Math.floor(random() * values.length)]!;

  // The server
  let current: MindmapDocument | null = null;
  let trouble: 'none' | 'offline' | 'error' | 'lost' = 'none';
  /** Of the other device, which must never be overwritten. */
  let foreign: string | null = null;
  const change = (doc: MindmapDocument, revision: number) => {
    current = { ...doc, revision, updatedAt: new Date().toISOString() };
    foreign = null;
    return current;
  };
  const answer = async (apply: () => MindmapDocument): Promise<MindmapDocument> => {
    const now = trouble;
    await later(pick([0, 20, 150, 300, 1500]));
    if (now === 'offline') throw new ApiNetworkError();
    if (now === 'error') throw new ApiError(500, 'internal_error', 'Oops');
    const result = apply();
    await later(pick([0, 20, 150, 300, 1500]));
    if (now === 'lost') throw new ApiNetworkError();
    return result;
  };

  // The device. Its storage outlives the app, a closed app does nothing any more
  const stored = new Map<string, string>();
  let uploads = 0;
  let failures = 0;
  const start = () => {
    const app = { isClosed: false };
    let uploading = false;
    const once = async (upload: () => Promise<MindmapDocument>) => {
      expect(uploading, `${seed}: two uploads at once`).toBe(false);
      uploading = true;
      uploads += 1;
      try {
        return await whileOpen(upload);
      } finally {
        uploading = false;
      }
    };
    /** What is on its way may still reach the server, but a closed app never hears of it. */
    const whileOpen = async (ask: () => Promise<MindmapDocument>) => {
      const [answer] = await Promise.allSettled([ask()]);
      if (app.isClosed) return new Promise<never>(() => {});
      if (answer.status === 'fulfilled') return answer.value;
      failures += 1;
      throw answer.reason;
    };
    const load = (id: string) => (stored.has(id) ? (JSON.parse(stored.get(id)!) as PendingSaveEntry) : null);
    const store: PendingStore = {
      save: (entry) => {
        if (!app.isClosed) stored.set(entry.mapId, JSON.stringify(entry));
        return true;
      },
      load,
      saveSent: (id, sent) => {
        const entry = load(id);
        if (entry && !app.isClosed) stored.set(id, JSON.stringify({ ...entry, sent }));
      },
      clear: (id) => void (app.isClosed || stored.delete(id)),
      list: () => [...stored.keys()].map((id) => load(id)!),
    };
    const saver = new MapSaver({
      save: (_id, doc, expected) =>
        once(() =>
          answer(() => {
            if (current!.revision !== expected) throw new ApiConflictError(current!, current!.revision, expected);
            return change(doc, expected + 1);
          }),
        ),
      create: (doc) =>
        once(() =>
          answer(() => {
            if (current) throw new ApiError(409, 'already_exists', 'exists');
            return change(doc, 1);
          }),
        ),
      load: () =>
        whileOpen(() =>
          answer(() => {
            if (!current) throw new ApiError(404, 'not_found', 'gone');
            return current;
          }),
        ),
      store,
    });
    return { saver, app };
  };

  let { saver, app } = start();
  const base = createMindmap({ id: 'm', title: 'Start' });
  let newest = 'Start';
  if (random() < 0.3) {
    saver.create(base);
  } else {
    current = base;
    saver.track('m', base.revision);
  }
  /** The newest version is never only in memory. */
  const check = (where: string) => {
    const kept = stored.has('m') ? text((JSON.parse(stored.get('m')!) as PendingSaveEntry).doc) : null;
    const isSafe = kept === newest || (current !== null && text(current) === newest) || foreign !== null;
    expect(isSafe, `${seed}: ${where}: ${newest}, stored ${kept}`).toBe(true);
    if (kept === null) expect(saver.unsent('m'), `${seed}: ${where}`).toBeNull();
    if (foreign !== null) expect(text(current!), `${seed}: ${where}`).toBe(foreign);
  };

  const typed = (value: string) => {
    newest = value;
    saver.change(write(saver.unsent('m')?.doc ?? current ?? base, value));
    expect(text((JSON.parse(stored.get('m')!) as PendingSaveEntry).doc), `${seed}: stored at once`).toBe(value);
  };

  for (let step = 0; step < STEPS; step++) {
    const action = random();
    let name = 'type';
    if (action < 0.55) {
      typed(`${seed}/${step}`);
    } else if (action < 0.65) {
      name = 'flush';
      const before = failures;
      const wasStuck = saver.state('m').conflict !== null;
      const asked = app;
      void saver.flush('m').then((arrived) => {
        if (asked.isClosed) return;
        count(arrived ? 'flush true' : 'flush false');
        if (arrived) expect(saver.unsent('m'), `${seed}: flush said true`).toBeNull();
        else expect(failures > before || wasStuck || saver.state('m').conflict !== null, `${seed}: flush said false for no reason`).toBe(true);
      });
    } else if (action < 0.72) {
      name = 'hide';
      saver.flushAll();
    } else if (action < 0.77) {
      name = 'resume';
      saver.resume();
    } else if (action < 0.83) {
      name = 'restart';
      app.isClosed = true;
      ({ saver, app } = start());
      // Without anything stored the map on the server is the newest one
      const left = saver.unsent('m');
      if (left) expect(text(left.doc), `${seed}: after a restart`).toBe(newest);
      else expect(text(current!), `${seed}: after a restart`).toBe(foreign ?? newest);
      if (!left) saver.track('m', current!.revision);
      saver.resume();
    } else if (action < 0.95) {
      trouble = pick(['none', 'none', 'offline', 'error', 'lost']);
      name = trouble;
    } else if (current && foreign === null && random() < 0.3) {
      name = 'other device';
      const isOpen = saver.unsent('m') !== null;
      change(write(current, `fremd ${seed}/${step}`), (current as MindmapDocument).revision + 1);
      foreign = text(current!);
      // Otherwise the app would load it
      if (!isOpen) typed(`${seed}/${step} danach`);
    }
    count(name);
    check(name);
    await vi.advanceTimersByTimeAsync(pick([0, 10, 100, 100, 200, 600, 2500]));
    check(`after ${name}`);
  }

  trouble = 'none';
  const before = uploads;
  await vi.advanceTimersByTimeAsync(120_000);
  check('end');
  const { conflict } = saver.state('m');
  if (conflict) {
    count('ends with a conflict');
    expect(text(conflict.localDoc), `${seed}: conflict`).toBe(newest);
    expect(text(JSON.parse(stored.get('m')!).doc), `${seed}: conflict`).toBe(newest);
    // Never with one of our own versions
    expect(text(conflict.serverDoc), `${seed}: conflict`).toMatch(/^fremd/);
  } else {
    count('ends saved');
    // The other device may have gone on from our newest version
    expect([text(current!), stored.size, saver.state('m').status], `${seed}: end`).toEqual([foreign ?? newest, 0, 'saved']);
  }
  await vi.advanceTimersByTimeAsync(120_000);
  expect(uploads - before, `${seed}: does not go on for ever`).toBeLessThan(10);
  app.isClosed = true;
}

beforeEach(() => void vi.useFakeTimers());
afterEach(() => void vi.useRealTimers());

it('the newest version always ends up on the server or stays on the device', async () => {
  for (let seed = 1; seed <= RUNS; seed++) await run(seed);
  if (process.env.MINDMAP_SAVER_RUNS) console.log(seen);
  for (const what of ['flush true', 'flush false', 'restart', 'lost', 'other device', 'ends with a conflict', 'ends saved']) {
    expect(seen[what], what).toBeGreaterThan(10);
  }
}, 120_000);
