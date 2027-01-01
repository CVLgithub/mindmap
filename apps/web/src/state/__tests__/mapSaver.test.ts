import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap, setNodeSize, type MindmapDocument } from '@mindmap/core';
import { ApiConflictError, ApiError, ApiNetworkError } from '../../api/client';
import { MapSaver, type PendingStore } from '../mapSaver';
import type { PendingSaveEntry } from '../pendingCopies';
import { FakeServer, text, write } from './fakes';

class MemoryStore implements PendingStore {
  readonly entries = new Map<string, string>();
  full = false;
  /** There is room as soon as something is removed. */
  fullUntilCleared = false;
  copy(): MemoryStore {
    const copy = new MemoryStore();
    for (const [mapId, raw] of this.entries) copy.entries.set(mapId, raw);
    return copy;
  }
  save(entry: PendingSaveEntry): boolean {
    if (!this.full) this.entries.set(entry.mapId, JSON.stringify(entry));
    return !this.full;
  }
  load(mapId: string): PendingSaveEntry | null {
    const raw = this.entries.get(mapId);
    return raw ? (JSON.parse(raw) as PendingSaveEntry) : null;
  }
  saveSent(mapId: string, sent: string[]): void {
    // Small enough to fit when a map does not
    const entry = this.load(mapId);
    if (entry) this.entries.set(mapId, JSON.stringify({ ...entry, sent }));
  }
  clear(mapId: string): void {
    this.entries.delete(mapId);
    if (this.fullUntilCleared) this.full = false;
  }
  list(): string[] {
    return [...this.entries.keys()];
  }
  // One tab only, see twoTabs.test.ts for more
  hasOthers = () => false;
  takeOver = async () => {};
  wasTaken = () => false;
}

let server: FakeServer;
let store: MemoryStore;
let saver: MapSaver;
let base: MindmapDocument;
let statuses: string[];

const start = () =>
  new MapSaver({
    save: server.save,
    create: server.create,
    load: server.load,
    store,
    onChange: (state) => statuses.push(state.status),
  });

const settle = (ms = 0) => vi.advanceTimersByTimeAsync(ms);

beforeEach(() => {
  vi.useFakeTimers();
  server = new FakeServer();
  store = new MemoryStore();
  statuses = [];
  base = server.add(createMindmap({ id: 'm', title: 'Start' }));
  saver = start();
  saver.track(base);
});

afterEach(() => {
  vi.useRealTimers();
});

describe('MapSaver: normal saving', () => {
  it('stores locally at once, sends after a short pause and then clears the local copy', async () => {
    saver.change(write(base, 'A'));
    expect(text(store.load('m')!.doc)).toBe('A');
    expect(server.received).toEqual([]);
    await settle(500);
    expect(server.text()).toBe('A');
    expect(store.load('m')).toBeNull();
    expect(saver.state('m').status).toBe('saved');
  });

  it('sends at the latest after two seconds even if changes keep coming', async () => {
    for (let i = 0; i < 12; i++) {
      saver.change(write(base, `A${i}`));
      await settle(200);
    }
    expect(server.received.length).toBeGreaterThan(0);
  });

  it('says "saving" when a change is not on the server after a moment, never "saved"', async () => {
    server.hold();
    saver.change(write(base, 'A'));
    await settle(1000);
    expect(saver.state('m').status).toBe('saving');
    server.release();
    await settle();
    expect(saver.state('m').status).toBe('saved');
  });
});

describe('MapSaver: measured sizes', () => {
  const measured = (doc: MindmapDocument) => setNodeSize(doc, doc.rootId, { width: 321, height: 99 }, doc.updatedAt);
  const sizeOnServer = () => server.maps.get('m')!.nodes[base.rootId]!.size.width;

  it('go out with a change that is waiting anyway', async () => {
    const changed = write(base, 'A');
    saver.change(changed);
    saver.refine(measured(changed));
    await settle(500);
    expect([server.received, sizeOnServer()]).toEqual([['A'], 321]);
  });

  it('are no reason to save', async () => {
    saver.refine(measured(base));
    await settle(5000);
    expect(server.received).toEqual([]);
    expect(saver.state('m').status).toBe('saved');
  });

  it('that come while the change is on its way do not send it twice', async () => {
    const changed = write(base, 'A');
    saver.change(changed);
    server.answerMs = 300;
    await settle(500);
    saver.refine(measured(changed));
    await settle(5000);
    expect(server.received).toEqual(['A']);
  });
});

describe('MapSaver: "saving" does not flicker (G4)', () => {
  it('stays quiet while every change arrives in time', async () => {
    server.answerMs = 300;
    for (let i = 0; i < 12; i++) {
      saver.change(write(base, `A${i}`));
      await settle(600);
    }
    await settle(1000);
    expect(new Set(statuses)).toEqual(new Set(['saved']));
    expect(server.text()).toBe('A11');
  });

  it('still says so when one change waits for long, until everything has arrived', async () => {
    server.answerMs = 300;
    saver.change(write(base, 'A'));
    await settle(600); // A is on its way
    saver.change(write(base, 'B'));
    server.answerMs = 5000;
    await settle(1100);
    expect(saver.state('m').status).toBe('saving');
    saver.change(write(base, 'C'));
    await settle(4500); // B has arrived, C is on its way
    expect(server.received).toEqual(['A', 'B', 'C']);
    expect(saver.state('m').status).toBe('saving');
    await settle(6000);
    expect(saver.state('m').status).toBe('saved');
  });
});

describe('MapSaver: a pause after every save', () => {
  /** Somebody types a letter every 100 ms, answers take 150 ms. */
  const type = async (letters: number, from = 0) => {
    for (let i = from; i < from + letters; i++) {
      saver.change(write(base, `A${i}`));
      expect(text(store.load('m')!.doc)).toBe(`A${i}`);
      await settle(100);
    }
  };
  beforeEach(() => {
    server.answerMs = 150;
  });

  it('does not send one version after the other while somebody types', async () => {
    await type(50);
    expect(server.received.length).toBeLessThanOrEqual(3);
    await settle(350 + 150);
    expect(server.text()).toBe('A49');
    expect(store.load('m')).toBeNull();
  });

  it('sends the rest at once if its pause is over already', async () => {
    server.answerMs = 1000;
    saver.change(write(base, 'A'));
    await settle(500);
    saver.change(write(base, 'B'));
    await settle(960);
    expect(server.received).toEqual(['A', 'B']);
  });

  it('flush does not wait for a pause, and only ends when everything is there', async () => {
    await type(5);
    const ends = vi.fn();
    void saver.flush('m').then(ends);
    await type(3, 5); // goes on while the first ones are on their way
    expect(ends).not.toHaveBeenCalled();
    await settle(300);
    expect(ends).toHaveBeenCalledExactlyOnceWith(true);
    expect(server.text()).toBe('A7');
  });

  it('hiding the page and leaving the map end the pause', async () => {
    for (const leave of [() => saver.flushAll(), () => void saver.flush('m')]) {
      saver.change(write(base, 'A'));
      await settle(500);
      saver.change(write(base, 'B')); // while A is on its way
      await settle(200);
      const before = server.received.length;
      leave();
      await settle();
      expect(server.received.length).toBe(before + 1);
      await settle(150);
      expect([server.text(), saver.state('m').status]).toEqual(['B', 'saved']);
    }
  });

  it('a map that is dropped when its answer arrives is not sent again', async () => {
    saver = new MapSaver({
      save: server.save,
      create: server.create,
      load: server.load,
      store,
      onChange: (_state, saved) => saved && saver.discard('m'),
    });
    saver.track(base);
    saver.change(write(base, 'A'));
    await settle(500);
    saver.change(write(base, 'B'));
    await settle(10_000);
    expect(server.received).toEqual(['A']);
  });
});

describe('MapSaver: leaving a map (S2-01)', () => {
  it('case 1: a change made while saving survives leaving the map', async () => {
    server.hold();
    saver.change(write(base, 'A'));
    await settle(500); // A is on its way
    saver.change(write(base, 'A+B'));
    void saver.flush('m'); // back button
    server.release();
    await settle();
    expect(server.received).toEqual(['A', 'A+B']);
    expect(server.text()).toBe('A+B');
    expect(store.load('m')).toBeNull();
  });

  it('case 1, app closed in between: the newer change stays stored with the new revision', async () => {
    server.hold();
    saver.change(write(base, 'A'));
    await settle(500);
    saver.change(write(base, 'A+B'));
    void saver.flush('m');
    server.offline = true; // A arrives, then the connection drops
    server.release();
    await settle();
    expect(text(store.load('m')!.doc)).toBe('A+B');
    expect(store.load('m')!.expectedRevision).toBe(base.revision + 1);

    server.offline = false;
    saver = start();
    saver.resume();
    await settle();
    expect(server.text()).toBe('A+B');
  });

  it('case 2: leaving right after a change sends it at once', async () => {
    saver.change(write(base, 'A'));
    await settle(100);
    void saver.flush('m');
    await settle();
    expect(server.text()).toBe('A');
  });

  it('case 3: a draft handed over while hiding the page is stored and sent', async () => {
    saver.change(write(base, 'Entwurf'));
    saver.flushAll();
    expect(text(store.load('m')!.doc)).toBe('Entwurf');
    await settle();
    expect(server.text()).toBe('Entwurf');
  });

  it('hiding the page during an upload lets the newer change outlive the page', async () => {
    server.hold();
    saver.change(write(base, 'A'));
    await settle(500); // A is on its way
    saver.change(write(base, 'A+B'));
    saver.flushAll();
    server.release();
    await settle();
    expect([server.received, server.keptAlive]).toEqual([['A', 'A+B'], ['A+B']]);

    saver.change(write(base, 'zurück')); // the page is back
    await settle(500);
    expect([server.text(), server.keptAlive]).toEqual(['zurück', ['A+B']]);
  });

  it('reopening at once continues with the newest text and causes no conflict', async () => {
    server.hold();
    saver.change(write(base, 'A'));
    void saver.flush('m');
    await settle();
    const unsent = saver.unsent('m');
    expect(text(unsent!.doc)).toBe('A');
    saver.change(write(unsent!.doc, 'A+B'));
    server.release();
    await settle(500);
    expect(saver.state('m').status).toBe('saved');
    expect(server.text()).toBe('A+B');
    expect(saver.unsent('m')).toBeNull();
  });

  it('flush waits for everything and reports whether it arrived', async () => {
    saver.change(write(base, 'A'));
    await expect(saver.flush('m')).resolves.toBe(true);
    server.offline = true;
    saver.change(write(base, 'B'));
    await expect(saver.flush('m')).resolves.toBe(false);
  });
});

describe('MapSaver: failures', () => {
  it('keeps the change after a failed attempt and tries again', async () => {
    server.offline = true;
    saver.change(write(base, 'A'));
    await settle(500);
    expect(saver.state('m').status).toBe('offline');
    expect(text(store.load('m')!.doc)).toBe('A');
    server.offline = false;
    await settle(2000);
    expect(server.text()).toBe('A');
    expect(saver.state('m').status).toBe('saved');
  });

  it('sends changes left behind by an earlier session on start', async () => {
    const other = server.add(createMindmap({ id: 'n', title: 'Zweite' }));
    server.offline = true;
    saver.track(other);
    saver.change(write(base, 'A'));
    saver.change(write(other, 'B'));
    await settle(500);

    server.offline = false;
    saver = start();
    saver.resume();
    await settle();
    expect([server.text('m'), server.text('n')]).toEqual(['A', 'B']);
    expect(store.list()).toEqual([]);
  });

  it('resume sends immediately once the connection is back', async () => {
    server.offline = true;
    saver.change(write(base, 'A'));
    await settle(500);
    server.offline = false;
    saver.resume();
    await settle();
    expect(server.text()).toBe('A');
  });
});

describe('MapSaver: changes that cannot arrive (S4-06)', () => {
  it('stops for a deleted map and keeps the changes', async () => {
    server.error = new ApiError(404, 'not_found', 'Map not found.');
    saver.change(write(base, 'A'));
    await settle(500);
    expect(saver.state('m').status).toBe('deleted');
    saver.change(write(base, 'B'));
    await settle(200_000);
    expect(server.received).toEqual(['A']);
    expect(text(store.load('m')!.doc)).toBe('B');
    expect(text(saver.waitingForDecision()[0]!.doc)).toBe('B');

    saver = start(); // also after a restart, for a map that is in no list any more
    saver.resume();
    await settle();
    expect(saver.waitingForDecision()[0]!.state.status).toBe('deleted');
    saver.discard('m');
    expect(saver.waitingForDecision()).toEqual([]);
  });

  it('asks again for a deleted map on return, it may have been restored (F1-05)', async () => {
    const gone = new ApiError(404, 'not_found', 'Map not found.');
    server.error = gone;
    saver.change(write(base, 'A'));
    await settle(500);
    saver.change(write(base, 'B'));
    saver.resume();
    await settle(200_000);
    // One attempt for each return, and the status does not change meanwhile
    expect(server.received).toEqual(['A', 'B']);
    expect(new Set(statuses.slice(statuses.indexOf('deleted')))).toEqual(new Set(['deleted']));

    server.error = null;
    saver.change(write(base, 'C'));
    await settle(200_000);
    expect(server.received).toEqual(['A', 'B']);
    saver.resume();
    await settle(500);
    expect(server.text()).toBe('C');
    expect(saver.state('m').status).toBe('saved');
    expect(store.load('m')).toBeNull();
  });

  it('also if an answer was lost before the map was deleted', async () => {
    server.loseNextAnswer = true;
    saver.change(write(base, 'A'));
    await settle(500);
    saver.change(write(base, 'B'));
    server.error = new ApiError(404, 'not_found', 'Map not found.');
    await settle(5000);
    expect(saver.state('m').status).toBe('deleted');
    server.error = null;
    saver.resume();
    await settle(500);
    expect([server.text(), saver.state('m').status]).toEqual(['B', 'saved']);
  });

  it.each([400, 413])('does not repeat a version the server rejects with %i', async (status) => {
    server.error = new ApiError(status, 'bad_request', 'No.');
    saver.change(write(base, 'A'));
    await settle(200_000);
    expect(server.received).toEqual(['A']);
    expect(saver.state('m')).toMatchObject({ status: 'failed', rejectedWith: status });

    server.error = null; // the next change may be fine again
    saver.change(write(base, 'B'));
    await settle(500);
    expect(saver.state('m')).toMatchObject({ status: 'saved', rejectedWith: null });
    expect(server.text()).toBe('B');
  });

  it.each([
    ['500', new ApiError(500, 'internal_error', 'Oops')],
    ['503', new ApiNetworkError('Neustart', 503)],
  ])('repeats after a server error %s with growing pauses, not as "offline"', async (_n, error) => {
    server.error = error;
    saver.change(write(base, 'A'));
    await settle(450);
    expect(saver.state('m').status).toBe('retrying');
    for (const [seconds, attempts] of [[2, 2], [5, 3], [15, 4], [60, 5], [60, 6]] as const) {
      await settle(seconds * 1000);
      expect(server.received.length).toBe(attempts);
    }
    server.error = null;
    await settle(60_000);
    expect(saver.state('m').status).toBe('saved');
  });

  it('never claims to be stored if the browser storage is full', async () => {
    store.full = true;
    server.offline = true;
    saver.change(write(base, 'A'));
    expect(saver.hasUnsecured()).toBe(true);
    await settle(500);
    expect(saver.state('m').status).toBe('unsecured');
    store.full = false; // room again
    await settle(2000);
    expect(saver.state('m').status).toBe('offline');
    expect(text(store.load('m')!.doc)).toBe('A');
    expect(saver.hasUnsecured()).toBe(false);
    server.offline = false;
    await settle(5000);
    expect(server.text()).toBe('A');
  });

  it.each(['conflict', 'deleted'])('stores what did not fit as soon as there is room, also with the status %s', async (status) => {
    store.full = true;
    if (status === 'conflict') await server.save('m', write(base, 'Vom Mac'), 1);
    else server.error = new ApiError(404, 'not_found', 'gone');
    saver.change(write(base, 'A'));
    await settle(5000);
    expect([saver.state('m').status, saver.hasUnsecured()]).toEqual([status, true]);
    saver.resume(); // still full
    await settle(5000);
    expect([saver.state('m').status, saver.hasUnsecured()]).toEqual([status, true]);
    store.full = false;
    saver.resume();
    await settle(5000);
    expect([saver.state('m').status, saver.hasUnsecured()]).toEqual([status, false]);
    expect(text(store.load('m')!.doc)).toBe('A');
  });

  it.each(['after the answer', 'before the answer'])('an old local copy never replaces newer changes, closed %s (F1-02)', async (when) => {
    server.offline = true;
    saver.change(write(base, 'A')); // fits
    await settle(500);
    store.full = true;
    saver.change(write(base, 'B')); // does not, and is only in memory
    server.offline = false;
    server.hold();
    saver.resume();
    await settle(500);
    expect(server.text()).toBe('B');
    if (when === 'before the answer') store = store.copy(); // what it does from now on is not seen any more
    server.release();
    await settle(500);

    store.full = false;
    const before = server.maps.get('m')!;
    saver = start();
    saver.resume();
    await settle(5000);
    expect(server.maps.get('m')).toEqual(before);
    if (when === 'after the answer') expect(store.entries.size).toBe(0);
    else expect(saver.state('m').status).toBe('conflict');
  });

  it('a copy of an older version of the app, without a stamp, is removed once it is saved', async () => {
    store.entries.set('m', JSON.stringify({ mapId: 'm', doc: write(base, 'A'), expectedRevision: 1, savedLocallyAt: '' }));
    saver = start();
    saver.resume();
    await settle(500);
    expect(server.text()).toBe('A');
    expect(store.entries.size).toBe(0);
  });

  it('an outdated local copy makes room for the changes after it', async () => {
    store.full = true;
    store.entries.set('m', JSON.stringify({ mapId: 'm', doc: write(base, 'A'), expectedRevision: 1, savedLocallyAt: '' }));
    saver = start();
    saver.change(write(base, 'B'));
    server.hold();
    await settle(500);
    saver.change(write(base, 'C'));
    store.fullUntilCleared = true;
    server.release();
    await settle();
    expect(text(store.load('m')!.doc)).toBe('C');
    await settle(1000);
    expect(server.text()).toBe('C');
    expect(store.entries.size).toBe(0);
  });

  it('a full storage does not matter while the server takes the changes', async () => {
    store.full = true;
    saver.change(write(base, 'A'));
    await settle(500);
    expect(statuses).not.toContain('unsecured');
    expect(saver.state('m').status).toBe('saved');
    expect(saver.hasUnsecured()).toBe(false);
  });
});

describe('MapSaver: answers that got lost (S4-03)', () => {
  it('recognises its own save instead of reporting a conflict', async () => {
    server.loseNextAnswer = true;
    saver.change(write(base, 'A'));
    await settle(500);
    expect(saver.state('m').status).toBe('offline');
    await settle(2000);
    expect(saver.state('m').status).toBe('saved');
    expect(server.maps.get('m')!.revision).toBe(base.revision + 1);
    expect(store.load('m')).toBeNull();
  });

  it('keeps the changes until it knows that the right thing was saved', async () => {
    server.garbleNextAnswer = true;
    saver.change(write(base, 'A'));
    await settle(500);
    expect(saver.state('m').status).toBe('retrying');
    expect(text(store.load('m')!.doc)).toBe('A');
    await settle(2000);
    expect(saver.state('m').status).toBe('saved');
    expect(server.maps.get('m')!.revision).toBe(base.revision + 1);
    expect(store.load('m')).toBeNull();
  });

  it('rejects a 200 answer whose revision did not advance or whose id does not match (F6-04)', async () => {
    const originalSave = server.save;
    let first = true;
    server.save = async (id, doc, expected, options) => {
      if (first) {
        first = false;
        return base; // stale revision returned as 200 OK
      }
      return originalSave(id, doc, expected, options);
    };
    saver = start();
    saver.track(base);
    saver.change(write(base, 'Wichtig'));
    await settle(500);
    expect(saver.state('m').status).toBe('retrying');
    expect(text(store.load('m')!.doc)).toBe('Wichtig');
    expect(server.text()).toBe('Start');
    await settle(2000);
    expect(saver.state('m').status).toBe('saved');
    expect(server.text()).toBe('Wichtig');
    expect(store.load('m')).toBeNull();
  });

  it('sends newer changes on top of its own save', async () => {
    server.loseNextAnswer = true;
    saver.change(write(base, 'A'));
    await settle(500);
    saver.change(write(base, 'A+B'));
    await settle(500);
    expect(server.text()).toBe('A+B');
    expect(saver.state('m').status).toBe('saved');
  });

  it('also after several lost attempts and a restart', async () => {
    server.loseNextAnswer = true;
    saver.change(write(base, 'A'));
    await settle(500);
    server.offline = true; // these attempts never arrive
    saver.change(write(base, 'A+B'));
    await settle(500);
    saver.change(write(base, 'A+B+C'));
    await settle(500);
    server.offline = false;
    saver = start();
    saver.resume();
    await settle();
    expect(server.text()).toBe('A+B+C');
    expect(saver.state('m').status).toBe('saved');
  });

  it('is still a conflict if another device saved after the lost answer', async () => {
    server.loseNextAnswer = true;
    saver.change(write(base, 'A'));
    await settle(500);
    const current = server.maps.get('m')!;
    await server.save('m', write(current, 'Vom iPhone'), current.revision);
    await settle(2000);
    expect(saver.state('m').status).toBe('conflict');
    expect(server.text()).toBe('Vom iPhone');
  });
});

describe('MapSaver: conflicts', () => {
  const otherDevice = async (value: string) => {
    const current = server.maps.get('m')!;
    await server.save('m', write(current, value), current.revision);
    server.received.length = 0;
  };

  it('a real conflict is reported and never overwritten', async () => {
    await otherDevice('Vom iPhone');
    saver.change(write(base, 'Vom Mac'));
    await settle(500);
    const state = saver.state('m');
    expect(state.status).toBe('conflict');
    expect(text(state.conflict!.serverDoc)).toBe('Vom iPhone');
    expect(text(store.load('m')!.doc)).toBe('Vom Mac');

    saver.change(write(base, 'Vom Mac 2')); // keeps working, still not sent
    saver.resume();
    await settle(120_000);
    expect(server.text()).toBe('Vom iPhone');
    expect(text(store.load('m')!.doc)).toBe('Vom Mac 2');
    expect(text(saver.state('m').conflict!.localDoc)).toBe('Vom Mac 2');
  });

  it('is found again after a restart', async () => {
    server.offline = true;
    saver.change(write(base, 'Vom Mac'));
    await settle(500);
    server.offline = false;
    await otherDevice('Vom iPhone');
    saver = start();
    saver.resume();
    await settle();
    expect(saver.state('m').status).toBe('conflict');
    expect(server.text()).toBe('Vom iPhone');
    expect(text(saver.unsent('m')!.doc)).toBe('Vom Mac');
  });

  it('keepLocal overwrites on request, unless the other side changed again', async () => {
    await otherDevice('Vom iPhone');
    saver.change(write(base, 'Vom Mac'));
    await settle(500);
    await otherDevice('Vom iPhone 2');
    await expect(saver.keepLocal('m')).resolves.toBe(false);
    expect(server.text()).toBe('Vom iPhone 2');
    expect(text(saver.state('m').conflict!.serverDoc)).toBe('Vom iPhone 2');
    await expect(saver.keepLocal('m')).resolves.toBe(true);
    expect(server.text()).toBe('Vom Mac');
    expect(store.load('m')).toBeNull();
  });

  it('changes for a deleted map never end up in a new one with its id (F1-01)', async () => {
    server.offline = true;
    saver.change(write(base, 'A'));
    await settle(500);
    const other = server.add({ ...createMindmap({ id: 'm', title: 'Neu' }), createdAt: '2026-01-01T00:00:00.000Z' });
    expect(other.revision).toBe(base.revision);
    server.offline = false;

    saver = start(); // the stored changes know as well which map they belong to
    saver.resume();
    await settle(500);
    expect(server.text()).toBe('Neu');
    expect(saver.state('m').conflict?.serverDoc).toEqual(other);
    await saver.keepLocal('m');
    await settle();
    expect(server.text()).toBe('A');
    // The next change goes out as usual
    saver.change(write(base, 'B'));
    await settle(1000);
    expect(server.text()).toBe('B');
    expect(saver.state('m').status).toBe('saved');
  });

  it('says "offline" but not "stored" while nothing is waiting', async () => {
    saver.track(base, 'offline');
    expect(saver.state('m').status).toBe('disconnected');
    server.offline = true;
    saver.change(write(base, 'Vom Mac'));
    await settle(500);
    expect(saver.state('m').status).toBe('offline');
  });

  it('refreshConflict brings the newest version of the other side', async () => {
    await otherDevice('Vom iPhone');
    saver.change(write(base, 'Vom Mac'));
    await settle(500);
    await expect(saver.refreshConflict('m')).resolves.toBe(false);
    await otherDevice('Vom iPhone 2');
    await expect(saver.refreshConflict('m')).resolves.toBe(true);
    expect(text(saver.state('m').conflict!.serverDoc)).toBe('Vom iPhone 2');
    await expect(saver.keepLocal('m')).resolves.toBe(true);

    server.offline = true;
    await expect(saver.refreshConflict('m')).resolves.toBe(false);
  });

  it('refreshConflict ends the conflict if the map was deleted, and keeps the changes', async () => {
    await otherDevice('Vom iPhone');
    saver.change(write(base, 'Vom Mac'));
    await settle(500);
    server.offline = true;
    await expect(saver.refreshConflict('m')).rejects.toBeInstanceOf(ApiNetworkError);
    expect(saver.state('m').status).toBe('conflict');
    server.offline = false;
    server.maps.delete('m');
    await expect(saver.refreshConflict('m')).resolves.toBe(true);
    expect(saver.state('m').status).toBe('deleted');
    expect(text(saver.unsent('m')!.doc)).toBe('Vom Mac');
  });

  it('discard drops the local side after the user chose the other one', async () => {
    await otherDevice('Vom iPhone');
    saver.change(write(base, 'Vom Mac'));
    await settle(500);
    saver.discard('m');
    expect(store.load('m')).toBeNull();
    expect(saver.unsent('m')).toBeNull();
  });
});

describe('MapSaver: maps created on this device', () => {
  const fresh = () => createMindmap({ id: 'neu', title: 'Neue Mindmap' });
  const isWaiting = () => saver.waiting().map((w) => [w.doc.id, w.isNew, w.stuck]);

  it('creates the map at once and sends later changes as usual', async () => {
    const doc = fresh();
    saver.create(doc);
    expect(store.load('neu')!.isNew).toBe(true);
    expect(saver.isOnServer('neu')).toBe(false);
    await settle();
    expect(saver.isOnServer('neu')).toBe(true);
    expect(saver.waiting()).toEqual([]);
    saver.change(write(doc, 'Klausur'));
    await settle(500);
    expect(server.received).toEqual(['neu: Neue Mindmap', 'Klausur']);
    expect(server.maps.get('neu')!.revision).toBe(2);
    expect(store.load('neu')).toBeNull();
  });

  it('keeps the text without connection, over a restart, and creates one map later', async () => {
    server.offline = true;
    const doc = fresh();
    saver.create(doc);
    saver.change(write(doc, 'Klausur'));
    await settle(500);
    expect(saver.state('neu').status).toBe('offline');
    expect(isWaiting()).toEqual([['neu', true, true]]);

    saver = start();
    expect(text(saver.unsent('neu')!.doc)).toBe('Klausur');
    server.offline = false;
    saver.resume();
    await settle();
    expect(server.received).toEqual(['neu: Klausur']);
    expect(store.load('neu')).toBeNull();
  });

  it('continues without a conflict if the answer to creating it was lost', async () => {
    server.loseNextAnswer = true;
    const doc = fresh();
    saver.create(doc);
    saver.change(write(doc, 'Klausur'));
    await settle(5000);
    expect(server.received).toEqual(['neu: Neue Mindmap', 'neu: Klausur', 'Klausur']);
    expect(text(server.maps.get('neu')!)).toBe('Klausur');
    expect(saver.state('neu').status).toBe('saved');
  });

  it('reports a conflict if the map was changed elsewhere after a lost answer', async () => {
    server.loseNextAnswer = true;
    const doc = fresh();
    saver.create(doc);
    saver.change(write(doc, 'Vom iPhone'));
    await settle();
    await server.save('neu', write(server.maps.get('neu')!, 'Vom Mac'), 1);
    await settle(5000);
    expect(saver.state('neu').status).toBe('conflict');
    expect(text(server.maps.get('neu')!)).toBe('Vom Mac');
    expect(text(saver.unsent('neu')!.doc)).toBe('Vom iPhone');
  });

  it('keeps the map if its id is taken but nothing is there, and creates it once that is over (F3-03)', async () => {
    server.halfFolders.add('neu');
    saver.create(write(fresh(), 'Klausur'));
    await settle(5000);
    expect(saver.state('neu').status).toBe('deleted');
    expect(saver.waitingForDecision().map(({ doc }) => text(doc))).toEqual(['Klausur']);

    saver = start();
    saver.resume();
    await settle(5000);
    expect(text(saver.unsent('neu')!.doc)).toBe('Klausur');
    server.halfFolders.clear();
    saver.resume();
    await settle();
    expect(text(server.maps.get('neu')!)).toBe('Klausur');
    expect(saver.state('neu').status).toBe('saved');
    expect(store.load('neu')).toBeNull();
  });
});
