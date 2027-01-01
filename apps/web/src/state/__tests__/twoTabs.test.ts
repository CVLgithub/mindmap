import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap, type MindmapDocument } from '@mindmap/core';
import { MapSaver } from '../mapSaver';
import { PendingCopies, isOnDevice } from '../pendingCopies';
import { FakeBrowser, FakeServer, LimitedStorage, text, write } from './fakes';

let server: FakeServer;
let storage: LimitedStorage;
let browser: FakeBrowser;
let base: MindmapDocument;
/** Maps that are being edited, by tab. */
let editing: Set<string>;
let replaced: string[];

interface Tab {
  id: string;
  saver: MapSaver;
  offline: boolean;
  /** Writes into the map, and sends it a little later. */
  type: (value: string) => void;
  status: () => string;
  close: () => void;
}

function open(id: string): Tab {
  const gone = new Promise<never>(() => {});
  const tab = { id, offline: false } as Tab;
  const ask = async <T>(run: () => Promise<T>): Promise<T> => {
    const isOffline = server.offline;
    server.offline ||= tab.offline;
    const answer = run();
    server.offline = isOffline;
    answer.catch(() => {});
    const settled = await answer.then(
      (value) => ({ value }),
      (error: unknown) => ({ error }),
    );
    if (!browser.open.has(id)) return gone;
    if ('error' in settled) throw settled.error;
    return settled.value;
  };
  const saver = new MapSaver({
    save: (...args) => ask(() => server.save(...args)),
    create: (doc) => ask(() => server.create(doc)),
    load: (mapId) => ask(() => server.load(mapId)),
    store: new PendingCopies(browser.tab(id)),
    mayReplace: () => !editing.has(id),
    onReplaced: () => replaced.push(id),
  });
  saver.resume();
  return Object.assign(tab, {
    saver,
    type: (value: string) => saver.change(write(saver.unsent('m')?.doc ?? server.maps.get('m') ?? base, value)),
    status: () => saver.state('m').status,
    close: () => {
      browser.open.delete(id);
      tab.offline = true;
    },
  });
}

const settle = (ms = 0) => vi.advanceTimersByTimeAsync(ms);
const keys = () => [...storage.items.keys()].filter((key) => !key.startsWith('mindmap:cache:')).sort();
/** Content of the copies on this device. */
const copies = () =>
  [...storage.items.entries()].flatMap(([key, raw]) => {
    const doc = key.startsWith('mindmap:pending:') ? (JSON.parse(raw) as { doc?: MindmapDocument }).doc : undefined;
    return doc ? [text(doc)] : [];
  });

beforeEach(() => {
  vi.useFakeTimers();
  server = new FakeServer();
  storage = new LimitedStorage();
  browser = new FakeBrowser();
  editing = new Set();
  replaced = [];
  vi.stubGlobal('window', { localStorage: storage });
  base = server.add(createMindmap({ id: 'm', title: 'Start' }));
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

describe('two tabs with the same map', () => {
  it('a conflict in one tab survives changes in the other one, and a reload (F1-03)', async () => {
    const a = open('a');
    let b = open('b');
    b.saver.track(base);
    a.type('A1');
    await settle(500);
    b.saver.change(write(base, 'NUR IN B'));
    await settle(500);
    expect(b.status()).toBe('conflict');

    a.type('A2');
    await settle(500);
    expect([server.text(), a.status()]).toEqual(['A2', 'saved']);
    expect(copies()).toEqual(['NUR IN B']);

    b.close();
    b = open('b');
    await settle(500);
    expect(text(b.saver.state('m').conflict!.localDoc)).toBe('NUR IN B');
  });

  it('a tab leaves alone what another open tab has not sent yet (F1-04)', async () => {
    const a = open('a');
    const b = open('b');
    a.offline = true;
    a.type('v1');
    await settle(500);
    b.saver.resume();
    await settle(500);
    expect(b.saver.unsent('m')).toBeNull();
    a.type('v2');
    a.offline = false;
    await settle(5000);
    b.saver.resume();
    await settle(5000);
    expect([server.text(), a.status(), b.status()]).toEqual(['v2', 'saved', 'saved']);
    expect(server.received).toEqual(['v2']);
  });

  it('exactly one tab takes over what a closed one has left behind', async () => {
    const a = open('a');
    a.offline = true;
    a.type('übrig');
    await settle(500);
    a.close();
    const others = [open('b'), open('c'), open('d')];
    await settle(5000);
    expect(server.received).toEqual(['übrig']);
    expect(others.map((tab) => tab.status())).toEqual(['saved', 'saved', 'saved']);
    expect(copies()).toEqual([]);
  });

  it('takes over copies of older versions of the app', async () => {
    const entry = { mapId: 'm', doc: write(base, 'alt'), expectedRevision: 1, savedLocallyAt: '2026-01-01' };
    storage.items.set('mindmap:pending:m', JSON.stringify(entry));
    storage.items.set('mindmap:sent:m', '["x"]');
    expect(isOnDevice('m')).toBe(true);
    open('a');
    await settle(500);
    expect(server.text()).toBe('alt');
    expect(keys()).toEqual([]);
    expect(isOnDevice('m')).toBe(false);
  });

  it('several copies of one map come one after the other, and none is lost', async () => {
    for (const id of ['a', 'b', 'c']) {
      const tab = open(id);
      tab.offline = true;
      tab.saver.change(write(base, `aus ${id}`));
      await settle(500);
    }
    for (const id of ['a', 'b', 'c']) browser.open.delete(id);

    const d = open('d');
    await settle(1000);
    expect(server.text()).toBe('aus a');
    for (const other of ['aus b', 'aus c']) {
      expect(text(d.saver.state('m').conflict!.localDoc)).toBe(other);
      await d.saver.keepLocal('m');
      expect(server.text()).toBe(other);
      await settle(1000);
    }
    expect([d.status(), copies()]).toEqual(['saved', []]);
  });

  it('waits for the tab’s own changes and for an open editor', async () => {
    const a = open('a');
    a.offline = true;
    a.type('übrig');
    await settle(500);
    a.close();

    const b = open('b');
    b.type('eigenes');
    await settle();
    expect(copies().sort()).toEqual(['eigenes', 'übrig']);
    editing.add('b');
    await settle(1000);
    expect(server.text()).toBe('eigenes');
    expect(copies()).toEqual(['übrig']);
    editing.delete('b');
    b.saver.resume();
    await settle(1000);
    expect(replaced).toEqual(['b']);
    expect(text(b.saver.state('m').conflict!.localDoc)).toBe('übrig');
  });

  it('a tab that was only asleep leaves its changes to the one that took them over', async () => {
    const a = open('a');
    a.offline = true;
    a.type('v1');
    await settle(500);
    browser.asleep.add('a');
    const b = open('b');
    await settle(500);
    expect(server.text()).toBe('v1');
    b.type('v2');
    await settle(500);

    browser.asleep.delete('a');
    a.offline = false;
    a.saver.resume();
    await settle(5000);
    expect([server.text(), a.status(), a.saver.unsent('m')]).toEqual(['v2', 'saved', null]);
    expect(replaced).toEqual(['b', 'a']);
    expect(keys()).toEqual([]);
  });

  it('but never gives up changes that nobody has taken over', async () => {
    const a = open('a');
    a.offline = true;
    a.type('v1');
    await settle(500);
    storage.items.clear(); // the browser cleared up
    a.offline = false;
    a.saver.resume();
    await settle(500);
    expect(server.text()).toBe('v1');
  });

  it('says so if what a closed tab has left behind does not fit, and takes it over later', async () => {
    const a = open('a');
    a.offline = true;
    a.saver.track(base);
    a.type('A');
    await settle(500);
    a.close();
    const set = storage.setItem.bind(storage);
    const full = vi.spyOn(storage, 'setItem').mockImplementation((key, value) => {
      if (key === 'mindmap:pending:m:b') throw new DOMException('full', 'QuotaExceededError');
      set(key, value);
    });
    const b = open('b');
    await settle(500);
    expect(b.saver.unsent('m')).toBeNull();
    expect(b.saver.hasNoRoomFor('m')).toBe(true);
    expect(copies()).toEqual(['A']);
    full.mockRestore();
    b.saver.resume();
    await settle(500);
    expect(b.saver.hasNoRoomFor('m')).toBe(false);
    expect([server.text(), copies()]).toEqual(['A', []]);
  });

  it('takes over with a full storage as well, and forgets old notes', async () => {
    const a = open('a');
    a.offline = true;
    a.type('übrig');
    await settle(500);
    a.close();
    storage.limit = storage.used();
    const b = open('b');
    b.offline = true;
    await settle(500);
    expect(copies()).toEqual(['übrig']);
    expect(text(b.saver.unsent('m')!.doc)).toBe('übrig');
    storage.limit = Infinity;
    storage.items.set('mindmap:pending:m:z', '{"taken":"x","at":"2026-01-01T00:00:00.000Z"}');
    vi.setSystemTime(new Date('2026-06-01'));
    b.saver.resume();
    await settle(500);
    expect(keys()).not.toContain('mindmap:pending:m:z');
  });
});
