import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { renameNode, validateDocument, type MindmapDocument, type MindmapNode } from '@mindmap/core';
import { makeMap, seeded, type Random } from '../../bench/data.js';
import { readWithKey } from '../fileCache.js';
import { countChanges, type VersionChanges } from '../history.js';
import { HistoryList, type HistoryVersionInfo } from '../historyList.js';
import { FileSystemStorage } from '../storage.js';

const NOW = Date.UTC(2026, 0, 5, 8, 0, 0);
/** These two have a lot to calculate, and the computer may be busy with something else. */
const PATIENT = { timeout: 180_000 };
/** Long enough for a file to count as settled. */
const settle = () => new Promise((resolve) => setTimeout(resolve, 130));
const pick = <T>(random: Random, list: readonly T[]): T => list[Math.floor(random() * list.length)]!;

/** As it was before B1-09. Only for comparing. */
function oldCountChanges(from: MindmapDocument, to: MindmapDocument): VersionChanges {
  const contentOf = (node: MindmapNode): string =>
    JSON.stringify([node.text, node.note ?? '', node.color, node.task, node.parentId, node.attachments, node.paperlessLinks]);
  const before = Object.values(from.nodes);
  return {
    removed: before.filter((node) => !to.nodes[node.id]).length,
    added: Object.keys(to.nodes).filter((id) => !from.nodes[id]).length,
    changed: before.filter((node) => {
      const other = to.nodes[node.id];
      return other && contentOf(other) !== contentOf(node);
    }).length,
  };
}

/** As it was before B1-09: reads every file. */
function oldList(mapDir: string): HistoryVersionInfo[] {
  const read = (file: string): MindmapDocument | null => {
    try {
      const doc = JSON.parse(fs.readFileSync(file, 'utf8')) as MindmapDocument;
      return validateDocument(doc).valid ? doc : null;
    } catch {
      return null;
    }
  };
  let newer = read(path.join(mapDir, 'map.json'))!;
  const versions: HistoryVersionInfo[] = [];
  for (const name of fs.readdirSync(path.join(mapDir, '.history')).sort().reverse()) {
    const doc = read(path.join(mapDir, '.history', name));
    if (!doc) continue;
    versions.push({
      versionId: path.basename(name, '.json'),
      revision: doc.revision,
      savedAt: doc.updatedAt,
      title: doc.title,
      nodeCount: Object.keys(doc.nodes).length,
      changesAfter: oldCountChanges(doc, newer),
    });
    newer = doc;
  }
  return versions;
}

const attachment = (id: string, width?: number) => ({
  id,
  type: 'image' as const,
  filename: `${id}.png`,
  mimeType: 'image/png',
  ...(width ? { width } : {}),
  createdAt: '2026-01-01T00:00:00.000Z',
});

describe('countChanges', () => {
  it('counts exactly as before, for every kind of change', PATIENT, () => {
    const counts = { removed: 0, added: 0, changed: 0 };
    const ways: Array<(node: MindmapNode, random: Random, map: MindmapDocument) => void> = [
      (node, random) => (node.text = pick(random, ['', 'a', 'ä', 'a\u0308', '\ud800', '\\ud800', '"', node.text])),
      (node, random) => (node.note = pick(random, ['', 'Notiz', undefined])),
      (node) => delete node.note,
      (node, random) => (node.color = pick(random, [null, 'red', 'blue'] as const)),
      (node, random) => (node.task = pick(random, [null, { checked: true }, { checked: false }, { checked: true, seit: 1 } as never])),
      (node, random, map) => (node.parentId = pick(random, [null, ...Object.keys(map.nodes)])),
      (node, random) => (node.attachments = pick(random, [[], [attachment('a')], [attachment('a', 5)], [attachment('b'), attachment('a')]])),
      // The same in another order counts as a change, as before
      (node) => (node.attachments = node.attachments.map((item) => Object.fromEntries(Object.entries(item).reverse()) as never)),
      (node, random) => (node.paperlessLinks = pick(random, [[], [{ documentId: 1, title: 'x' }], [{ title: 'x', documentId: 1 }]] as never[])),
      (node) => (node.collapsed = !node.collapsed),
      (node) => (node.position = { x: 1, y: 2 }),
      (node, _, map) => delete map.nodes[node.id],
      (node, _, map) => (map.nodes[`neu-${node.id}`] = { ...node, id: `neu-${node.id}` }),
      // Names that every object knows
      (node, _, map) => (map.nodes.constructor = { ...node, id: 'constructor' } as never),
    ];
    for (let seed = 1; seed <= 4000; seed++) {
      const random = seeded(seed);
      const before = makeMap(random, 'm', 8, NOW);
      for (const node of Object.values(before.nodes)) if (random() < 0.3) pick(random, ways)(node, random, before);
      const after = structuredClone(before);
      for (const node of Object.values(after.nodes)) if (random() < 0.5) pick(random, ways)(node, random, after);
      const result = countChanges(before, after);
      if (JSON.stringify(result) !== JSON.stringify(oldCountChanges(before, after))) {
        expect(result, `seed ${seed}`).toEqual(oldCountChanges(before, after));
      }
      for (const key of ['removed', 'added', 'changed'] as const) counts[key] += result[key];
    }
    for (const count of Object.values(counts)) expect(count).toBeGreaterThan(1000);
  });
});

describe('the list of versions', () => {
  let dir: string;
  let storage: FileSystemStorage;
  beforeEach(async () => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-historylist-test-'));
    storage = new FileSystemStorage(dir);
    await storage.init();
  });
  afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

  const mapDir = () => path.join(dir, 'm');
  const versionFile = (name: string) => path.join(mapDir(), '.history', name);
  const names = () => fs.readdirSync(path.join(mapDir(), '.history')).sort();
  const change = async (random: Random, text: string) => {
    const map = await storage.getMap('m');
    const id = pick(random, Object.keys(map.nodes));
    await storage.saveMap('m', renameNode(map, id, text), map.revision);
  };

  it('is always the same as if every file was read', PATIENT, async () => {
    const random = seeded(7);
    await storage.createMap({ id: 'm', map: makeMap(random, 'm', 20, NOW) });
    const replace = (file: string, edit: (content: string) => string) => {
      const content = edit(fs.readFileSync(file, 'utf8'));
      if (random() < 0.5) return fs.writeFileSync(file, content);
      fs.writeFileSync(path.join(dir, 'neu'), content);
      fs.renameSync(path.join(dir, 'neu'), file);
    };
    const anyVersion = () => versionFile(pick(random, names()));
    const withText = (text: string) => (content: string) => {
      const map = JSON.parse(content) as MindmapDocument;
      map.nodes.root!.text = text;
      return JSON.stringify(map);
    };
    const ways: Array<(i: number) => unknown> = [
      (i) => change(random, `Text ${i}`),
      (i) => change(random, `Text ${i}`),
      (i) => replace(path.join(mapDir(), 'map.json'), withText(`Von außen ${i}`)),
      (i) => replace(anyVersion(), (content) => (content.startsWith('{ kaputt') ? content : withText(`Version ${i}`)(content))),
      () => replace(anyVersion(), () => '{ kaputt'),
      () => fs.unlinkSync(anyVersion()),
      () => fs.copyFileSync(anyVersion(), versionFile(`rev-000000-${Math.floor(random() * 1e6)}-0001-aa.json`)),
      async () => {
        await storage.moveToTrash('m');
        await storage.restoreFromTrash('m');
      },
      async () => {
        const list = await storage.listHistory('m');
        await storage.restoreHistoryVersion('m', pick(random, list).versionId);
      },
    ];
    for (let i = 0; i < 5; i++) await change(random, `Anfang ${i}`);
    for (let i = 0; i < 100; i++) {
      await change(random, `Stand ${i}`);
      await pick(random, ways)(i);
      if (random() < 0.5) await settle();
      // The second one mostly comes from what the first one remembered
      expect(await storage.listHistory('m'), `step ${i}`).toEqual(oldList(mapDir()));
      expect(await storage.listHistory('m'), `step ${i}`).toEqual(oldList(mapDir()));
    }
  });

  it('works while the map is being saved and versions are thinned out', async () => {
    const random = seeded(8);
    await storage.createMap({ id: 'm', map: makeMap(random, 'm', 50, NOW) });
    for (let i = 0; i < 25; i++) await change(random, `Anfang ${i}`);
    await settle();
    let isSaving = true;
    const saving = (async () => {
      for (let i = 0; i < 60; i++) await change(random, `Text ${i}`);
      isSaving = false;
    })();
    while (isSaving) {
      const list = await storage.listHistory('m');
      expect(list.length).toBeGreaterThan(15);
      for (const { changesAfter } of list) expect(changesAfter).toMatchObject({ removed: 0, added: 0 });
    }
    await saving;
    expect(await storage.listHistory('m')).toEqual(oldList(mapDir()));
  });

  it('fails like before if the map is missing or broken', async () => {
    await expect(storage.listHistory('m')).rejects.toThrow('Map not found.');
    await storage.createMap({ id: 'm', title: 'M' });
    await change(seeded(1), 'Neu');
    await settle();
    expect(await storage.listHistory('m')).toHaveLength(1);
    fs.writeFileSync(path.join(mapDir(), 'map.json'), '{ kaputt');
    await expect(storage.listHistory('m')).rejects.toThrow('Corrupted JSON in "map.json".');
    fs.unlinkSync(path.join(mapDir(), 'map.json'));
    await expect(storage.listHistory('m')).rejects.toThrow('Map not found.');
  });

  describe('reading', () => {
    let reads: string[];
    let list: HistoryList;
    let files: string[];
    const write = (file: string, i: number) =>
      fs.writeFileSync(file, JSON.stringify(makeMap(seeded(i), 'm', 10, NOW)));
    const listOf = async (id = 'm') => {
      const file = path.join(dir, 'map.json');
      const load = async () => {
        reads.push('map.json');
        return JSON.parse(fs.readFileSync(file, 'utf8')) as MindmapDocument;
      };
      return list.list(id, { key: (await readWithKey(file)).key, load }, files);
    };
    const readBy = async (run: () => Promise<unknown>) => {
      reads = [];
      await run();
      return reads.sort();
    };

    beforeEach(async () => {
      reads = [];
      list = new HistoryList(async (file) => {
        reads.push(path.basename(file));
        const { raw, key } = await readWithKey(file);
        try {
          return { key, doc: JSON.parse(raw.toString()) as MindmapDocument };
        } catch {
          return { key, doc: null };
        }
      });
      files = [5, 4, 3, 2, 1].map((i) => path.join(dir, `v${i}.json`));
      files.forEach(write);
      write(path.join(dir, 'map.json'), 9);
      await settle();
    });

    it('reads a version only again if it or the next one has changed', async () => {
      expect(await readBy(listOf)).toEqual(['map.json', 'v1.json', 'v2.json', 'v3.json', 'v4.json', 'v5.json']);
      const before = await listOf();
      expect(await readBy(listOf)).toEqual([]);

      write(path.join(dir, 'map.json'), 10);
      await settle();
      expect(await readBy(listOf)).toEqual(['map.json', 'v5.json']);
      expect((await listOf()).slice(1)).toEqual(before.slice(1));

      write(files[2]!, 11);
      await settle();
      // v3 has changed, v2 is compared to it, and v4 is what v3 is compared to
      expect(await readBy(listOf)).toEqual(['v2.json', 'v3.json', 'v4.json']);
      expect(await readBy(listOf)).toEqual([]);
    });

    it('remembers files that are no maps, and notices when they are', async () => {
      fs.writeFileSync(files[1]!, '{ kaputt');
      await settle();
      expect(await listOf()).toHaveLength(4);
      expect(await readBy(listOf)).toEqual([]);
      write(files[1]!, 12);
      expect(await listOf()).toHaveLength(5);
    });

    it('reads everything again if a version disappears in the meantime', async () => {
      await listOf();
      write(files[1]!, 13);
      const complete = list['read'];
      Object.assign(list, {
        read: async (file: string) => {
          // v4 has to be compared to v5, which was fine a moment ago
          if (file === files[1]) fs.rmSync(files[0]!, { force: true });
          return complete(file);
        },
      });
      expect((await listOf()).map((info) => info.versionId)).toEqual(['v4', 'v3', 'v2', 'v1']);
    });

    it('gives out copies and forgets the maps that were not asked for lately', async () => {
      const [first] = await listOf();
      first!.changesAfter.added = 99;
      first!.title = 'verändert';
      expect((await listOf())[0]).not.toMatchObject({ title: 'verändert' });
      expect((await listOf())[0]!.changesAfter.added).not.toBe(99);

      for (let i = 0; i < 19; i++) await listOf(`n${i}`);
      expect(await readBy(listOf)).toEqual([]);
      await listOf('n19');
      expect(await readBy(listOf)).toEqual([]);
      expect(await readBy(() => listOf('n0'))).toHaveLength(6);
    });

    it('lets others have their turn between two versions', async () => {
      let turns = 0;
      let isDone = false;
      const count = () => {
        turns += 1;
        if (!isDone) setImmediate(count);
      };
      const turnOfRead: number[] = [];
      // Needs no turn of its own, unlike reading from the disk
      Object.assign(list, {
        read: async (file: string) => {
          turnOfRead.push(turns);
          return { key: null, doc: JSON.parse(fs.readFileSync(file, 'utf8')) };
        },
      });
      count();
      await listOf();
      isDone = true;
      expect(new Set(turnOfRead).size).toBe(files.length);
    });
  });
});
