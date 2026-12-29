import { describe, expect, it } from 'vitest';
import { addChild, createMindmap, type MindmapDocument } from '@mindmap/core';
import { ApiConflictError, ApiError, ApiNetworkError } from '../../api/client';
import { deliverQuickNotes, type QuickNotesApi } from '../quickNotes';
import { QUICK_NOTES_ID, newMapId, summaryOf, withWaitingMaps } from '../mapList';

const note = (id: string, text: string, minute = 0) => ({
  id,
  text,
  createdAt: `2026-01-02T03:${String(minute).padStart(2, '0')}:00.000Z`,
});

/** Runs `before` ahead of the next save, like a change on another device. */
class FakeApi implements QuickNotesApi {
  maps = new Map<string, MindmapDocument>();
  before: (() => void) | null = null;
  loseNextAnswer = false;

  listMaps = async () => [...this.maps.values()].map((doc) => summaryOf(doc));
  getMap = async (id: string) => {
    const doc = this.maps.get(id);
    if (!doc) throw new ApiError(404, 'not_found', 'missing');
    return doc;
  };
  createMap = async (input: { id: string; title: string }) => {
    if (this.maps.has(input.id)) throw new ApiError(409, 'already_exists', 'exists');
    this.maps.set(input.id, createMindmap(input));
    return this.maps.get(input.id)!;
  };
  saveMap = async (id: string, doc: MindmapDocument, expected: number) => {
    this.before?.();
    this.before = null;
    const current = await this.getMap(id);
    if (current.revision !== expected) {
      throw new ApiConflictError(current, current.revision, expected);
    }
    this.maps.set(id, { ...doc, revision: expected + 1 });
    if (this.loseNextAnswer) {
      this.loseNextAnswer = false;
      throw new ApiNetworkError();
    }
    return this.maps.get(id)!;
  };

  texts(id = QUICK_NOTES_ID): string[] {
    const doc = this.maps.get(id)!;
    return doc.nodes[doc.rootId]!.childIds.map((child) => doc.nodes[child]!.text);
  }
}

describe('deliverQuickNotes', () => {
  it('creates the map if it is missing and adds the notes, the oldest first', async () => {
    const api = new FakeApi();
    await deliverQuickNotes([note('b', ' Zwei ', 2), note('a', 'Eins', 1), note('c', '  ')], api);
    expect(api.texts()).toEqual(['Eins', 'Zwei']);
  });

  it('uses a map with this title', async () => {
    const api = new FakeApi();
    api.maps.set('m-1', createMindmap({ id: 'm-1', title: 'schnellnotizen' }));
    await deliverQuickNotes([note('a', 'Eins')], api);
    expect(api.texts('m-1')).toEqual(['Eins']);
    expect(api.maps.size).toBe(1);
  });

  it('adds nothing twice after a lost answer', async () => {
    const api = new FakeApi();
    api.loseNextAnswer = true;
    await expect(deliverQuickNotes([note('a', 'Eins')], api)).rejects.toThrow(ApiNetworkError);
    await deliverQuickNotes([note('a', 'Eins'), note('b', 'Zwei', 1)], api);
    expect(api.texts()).toEqual(['Eins', 'Zwei']);
  });

  it('keeps a change made elsewhere at the same time', async () => {
    const api = new FakeApi();
    await api.createMap({ id: QUICK_NOTES_ID, title: 'Schnellnotizen' });
    api.before = () => {
      const doc = api.maps.get(QUICK_NOTES_ID)!;
      const next = addChild(doc, doc.rootId, 'Vom Mac').doc;
      api.maps.set(QUICK_NOTES_ID, { ...next, revision: doc.revision + 1 });
    };
    await deliverQuickNotes([note('a', 'Eins')], api);
    expect(api.texts()).toEqual(['Vom Mac', 'Eins']);
  });

  it('creates the map again if it goes to the trash in between', async () => {
    const api = new FakeApi();
    await api.createMap({ id: QUICK_NOTES_ID, title: 'Schnellnotizen' });
    api.before = () => api.maps.clear();
    await deliverQuickNotes([note('a', 'Eins')], api);
    expect(api.texts()).toEqual(['Eins']);
  });
});

describe('map list', () => {
  it('shows the version of this device for waiting maps, the newest first', () => {
    const at = (id: string, title: string, updatedAt: string) => ({
      ...summaryOf(createMindmap({ id, title })),
      updatedAt,
    });
    const server = [at('a', 'Alt', '2026-01-01'), at('b', 'B', '2026-01-02')];
    const waiting = [at('a', 'Neu', '2026-01-04'), at('n', 'Nur hier', '2026-01-03')].map(
      (summary) => ({ summary, isNew: false, stuck: true }),
    );
    server[0]!.pinned = true; // only the server knows that
    const shown = withWaitingMaps(server, waiting);
    expect(shown.map((m) => m.title)).toEqual(['Neu', 'Nur hier', 'B']);
    expect(shown.map((m) => m.pinned)).toEqual([true, false, false]);
  });

  it('makes valid ids', () => {
    expect(newMapId()).toMatch(/^m-[0-9a-z]{12}$/);
  });
});
