import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { renameNode } from '@mindmap/core';
import { ConflictError } from '../errors.js';
import { FileSystemStorage } from '../storage.js';

/** A device may still have changes for a deleted map. They must not end up in a new one with its id. */
describe('ids of deleted maps', () => {
  let dir: string;
  let storage: FileSystemStorage;
  const create = async (title: string) => (await storage.createMap({ title })).id;

  beforeEach(async () => {
    dir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-id-test-'));
    storage = new FileSystemStorage(dir);
    await storage.init();
  });
  afterEach(() => fs.rm(dir, { recursive: true, force: true }));

  it('a new map never gets the id of one in the trash', async () => {
    expect([await create('Plan'), await create('Plan'), await create('Planung')]).toEqual(['plan', 'plan-2', 'planung']);
    await storage.moveToTrash('plan');
    await storage.moveToTrash('plan-2');
    expect([await create('Plan'), await create('Planung'), await create('Pla')]).toEqual(['plan-3', 'planung-2', 'pla']);
  });

  it('also if the folder in the trash has another name', async () => {
    await storage.createMap({ id: 'plan', title: 'Plan' });
    await storage.moveToTrash('plan');
    await storage.createMap({ id: 'plan', title: 'Plan' });
    const second = await storage.moveToTrash('plan');
    expect(second.id).not.toBe('plan');
    await storage.deleteFromTrash('plan');
    expect(await create('Plan')).toBe('plan-2');
    await fs.rm(path.join(dir, '.trash', second.id, '.trash-meta.json'));
    expect(await create('Plan')).toBe('plan');
  });

  it('restoring gives the old id back, and deleting for good frees it', async () => {
    await create('Plan');
    await storage.moveToTrash('plan');
    expect((await storage.restoreFromTrash('plan')).map.id).toBe('plan');
    await storage.moveToTrash('plan');
    await storage.deleteFromTrash('plan');
    expect(await create('Plan')).toBe('plan');
  });

  it('keeps ids apart while maps are created and deleted at the same time', async () => {
    const ids: string[] = [];
    await Promise.all(
      Array.from({ length: 12 }, async () => {
        const id = await create('Plan');
        ids.push(id);
        await storage.moveToTrash(id);
      }),
    );
    expect(new Set(ids).size).toBe(12);
  });

  describe('the same id again, after deleting for good or for the quick notes', () => {
    /** Both have revision 2. The first one is what a device without connection still has. */
    const twoMaps = async () => {
      const make = async (text: string) => {
        const map = await storage.createMap({ id: 'notizen', title: 'Notizen' });
        return storage.saveMap('notizen', renameNode(map, map.rootId, text), 1);
      };
      const old = await make('alt');
      await storage.deleteFromTrash((await storage.moveToTrash('notizen')).id);
      await new Promise((resolve) => setTimeout(resolve, 5));
      return { old, current: await make('neu') };
    };

    it('is a conflict if the app says which map it means', async () => {
      const { old, current } = await twoMaps();
      expect(old.revision).toBe(current.revision);
      await expect(storage.saveMap('notizen', old, old.revision, old.createdAt)).rejects.toBeInstanceOf(ConflictError);
      expect(await storage.getMap('notizen')).toEqual(current);
      // Chosen after the conflict: the old content, based on the new map
      const chosen = await storage.saveMap('notizen', old, current.revision, current.createdAt);
      expect(chosen.nodes[chosen.rootId]!.text).toBe('alt');
    });

    it('older apps, which do not say it, can always solve a conflict', async () => {
      const { old, current } = await twoMaps();
      await expect(storage.saveMap('notizen', old, 1)).rejects.toBeInstanceOf(ConflictError);
      expect((await storage.saveMap('notizen', old, current.revision)).revision).toBe(current.revision + 1);
    });

    it('copies and imports are maps of their own, a map made on a device keeps its time', async () => {
      const source = { ...(await storage.createMap({ title: 'Plan' })), createdAt: '2026-01-01T00:00:00.000Z' };
      expect((await storage.createMap({ title: 'Kopie', map: source })).createdAt).not.toBe(source.createdAt);
      expect((await storage.createMap({ id: 'm-1', map: source })).createdAt).toBe(source.createdAt);
    });
  });
});
