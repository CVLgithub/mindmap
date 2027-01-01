import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap } from '@mindmap/core';
import { PendingCopies } from '../pendingCopies';
import { loadMapView, loadOfflineCache, saveMapView, saveOfflineCache } from '../storage';
import { FakeBrowser, LimitedStorage } from './fakes';

let storage: LimitedStorage;
let copies: PendingCopies;

beforeEach(() => {
  storage = new LimitedStorage();
  vi.stubGlobal('window', { localStorage: storage });
  copies = new PendingCopies(new FakeBrowser().tab('a'));
});

afterEach(() => vi.unstubAllGlobals());

const map = (id: string) => createMindmap({ id, title: id });
const pending = (id: string) => ({
  mapId: id,
  doc: map(id),
  expectedRevision: 1,
  savedLocallyAt: '2026-01-01T00:00:00.000Z',
});

describe('local storage of maps', () => {
  it('keeps the 30 maps opened last', () => {
    for (let i = 0; i < 32; i++) saveOfflineCache(map(`m${i}`));
    saveOfflineCache(map('m2')); // opened again
    saveOfflineCache(map('neu'));
    expect(['m0', 'm1', 'm3'].map(loadOfflineCache)).toEqual([null, null, null]);
    expect(loadOfflineCache('m2')?.id).toBe('m2');
    expect(loadOfflineCache('m4')?.id).toBe('m4');
  });

  it('drops the oldest cached maps for unsent changes, never other unsent changes', () => {
    copies.save(pending('offen'));
    for (const id of ['alt', 'mittel', 'neu']) saveOfflineCache(map(id));
    storage.limit = storage.used() + 100;
    expect(copies.save(pending('jetzt'))).toBe(true);
    expect(loadOfflineCache('alt')).toBeNull();
    expect(loadOfflineCache('neu')?.id).toBe('neu');
    expect(copies.list().sort()).toEqual(['jetzt', 'offen']);
  });

  it('reports if there is no room at all and leaves the last stored version', () => {
    copies.save(pending('offen'));
    storage.limit = storage.used();
    expect(copies.save(pending('noch-eine-mindmap'))).toBe(false);
    expect(copies.load('offen')?.mapId).toBe('offen');
  });

  it('reports a storage that cannot be used', () => {
    vi.stubGlobal('window', {
      get localStorage(): Storage {
        throw new DOMException('', 'SecurityError');
      },
    });
    expect(copies.save(pending('m'))).toBe(false);
    expect(copies.list()).toEqual([]);
  });

  it('remembers how a map was left and ignores what cannot be read', () => {
    const view = {
      mode: 'outline' as const,
      selectedId: 'a',
      camera: { nodeId: 'a', dx: 1, dy: -2, zoom: 0.8 },
    };
    saveMapView('m', view);
    expect(loadMapView('m')).toEqual(view);
    expect(loadMapView('other')).toBeNull();
    storage.items.set('mindmap:view:m', '{"mode":"x","camera":{"nodeId":"a","dx":null}}');
    expect(loadMapView('m')).toEqual({ mode: 'mindmap', selectedId: null, camera: null });
    storage.items.set('mindmap:view:m', 'broken');
    expect(loadMapView('m')).toBeNull();
  });

  it('keeps fingerprints of sent versions with the entry until it is cleared', () => {
    copies.save(pending('m'));
    copies.saveSent('m', ['a', 'b']);
    expect(copies.load('m')?.sent).toEqual(['a', 'b']);
    copies.clear('m');
    copies.save(pending('m'));
    expect(copies.load('m')?.sent).toEqual([]);
  });
});
