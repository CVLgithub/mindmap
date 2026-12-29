import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap } from '@mindmap/core';
import {
  clearPending,
  listPendingEntries,
  loadMapView,
  loadOfflineCache,
  loadPending,
  saveMapView,
  saveOfflineCache,
  savePending,
  saveSentHashes,
} from '../storage';

/** localStorage with a limit, counted in characters like in browsers. */
class LimitedStorage {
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

let storage: LimitedStorage;

beforeEach(() => {
  storage = new LimitedStorage();
  vi.stubGlobal('window', { localStorage: storage });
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
    savePending(pending('offen'));
    for (const id of ['alt', 'mittel', 'neu']) saveOfflineCache(map(id));
    storage.limit = storage.used() + 100;
    expect(savePending(pending('jetzt'))).toBe(true);
    expect(loadOfflineCache('alt')).toBeNull();
    expect(loadOfflineCache('neu')?.id).toBe('neu');
    expect(listPendingEntries().map((e) => e.mapId).sort()).toEqual(['jetzt', 'offen']);
  });

  it('reports if there is no room at all and leaves the last stored version', () => {
    savePending(pending('offen'));
    storage.limit = storage.used();
    expect(savePending(pending('noch-eine-mindmap'))).toBe(false);
    expect(loadPending('offen')?.mapId).toBe('offen');
  });

  it('reports a storage that cannot be used', () => {
    vi.stubGlobal('window', {
      get localStorage(): Storage {
        throw new DOMException('', 'SecurityError');
      },
    });
    expect(savePending(pending('m'))).toBe(false);
    expect(listPendingEntries()).toEqual([]);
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
    savePending(pending('m'));
    saveSentHashes('m', ['a', 'b']);
    expect(loadPending('m')?.sent).toEqual(['a', 'b']);
    clearPending('m');
    savePending(pending('m'));
    expect(loadPending('m')?.sent).toEqual([]);
  });
});
