import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, expect, it } from 'vitest';
import { addChild, type MindmapDocument } from '@mindmap/core';
import { FileSystemStorage } from '../storage.js';

let dir: string;
let storage: FileSystemStorage;
beforeEach(async () => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-order-'));
  storage = new FileSystemStorage(dir);
  await storage.init();
});
afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

const mapFile = () => path.join(dir, 'v', 'map.json');
const add = (map: MindmapDocument, text: string) => storage.saveMap('v', addChild(map, map.rootId, text).doc, map.revision);
const texts = (map: MindmapDocument) => Object.values(map.nodes).map((node) => node.text);

it('keeps the new versions after somebody has put an old file in the place of the map (README)', async () => {
  let map = await storage.createMap({ id: 'v', title: 'V' });
  let old = '';
  for (let i = 0; i < 40; i++) {
    map = await add(map, `alt${i}`);
    if (i === 4) old = fs.readFileSync(mapFile(), 'utf8');
  }
  fs.writeFileSync(mapFile(), old);
  map = await storage.getMap('v');
  expect(map.revision).toBe(6);
  for (let i = 0; i < 8; i++) map = await add(map, `neu${i}`);

  const list = await storage.listHistory('v');
  expect(list.slice(0, 8).map(({ revision }) => revision)).toEqual([13, 12, 11, 10, 9, 8, 7, 40]);
  for (const [i, { versionId, changesAfter }] of list.slice(0, 7).entries()) {
    const version = await storage.getHistoryVersion('v', versionId);
    expect(texts(version)).toContain(`neu${6 - i}`);
    expect(texts(version)).not.toContain(`neu${7 - i}`);
    expect(changesAfter).toEqual({ removed: 0, added: 1, changed: 0 });
  }
});

it('keeps a version from outside that says it is older than the others', async () => {
  let map = await storage.createMap({ id: 'v', title: 'V' });
  for (let i = 0; i < 30; i++) map = await add(map, `n${i}`);
  const updatedAt = (await storage.listHistory('v')).at(-3)!.savedAt;
  fs.writeFileSync(mapFile(), JSON.stringify({ ...addChild(map, map.rootId, 'von außen').doc, updatedAt }));
  await storage.saveMap('v', map);
  const saved = await Promise.all((await storage.listHistory('v')).map(({ versionId }) => storage.getHistoryVersion('v', versionId)));
  expect(saved.some((version) => texts(version).includes('von außen'))).toBe(true);
});
