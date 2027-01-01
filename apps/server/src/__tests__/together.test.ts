import * as realFs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { renameNode, type MindmapDocument, type NodeAttachment } from '@mindmap/core';
import { FileSystemStorage } from '../storage.js';

const disk = vi.hoisted(() => ({ before: (async () => {}) as (name: string, file: string) => Promise<void> }));

vi.mock('node:fs/promises', async (importOriginal) => {
  const fs = await importOriginal<typeof import('node:fs/promises')>();
  const hooked = Object.fromEntries(
    (['open', 'mkdir', 'access', 'rename', 'unlink', 'readdir', 'readFile', 'stat', 'link'] as const).map((name) => [
      name,
      async (...args: unknown[]) => {
        await disk.before(name, String(args[0]));
        return (fs[name] as (...args: unknown[]) => Promise<unknown>)(...args);
      },
    ]),
  );
  return { ...fs, ...hooked };
});

const SVG = '<svg></svg>';
let dir: string;
let storage: FileSystemStorage;
const sketch = (filename = 'neu.svg') =>
  storage.saveAsset('m', { mimeType: 'image/svg+xml', buffer: Buffer.from(SVG), type: 'sketch', filename });
const photo = () =>
  storage.receiveAsset(
    'm',
    'image/png',
    (async function* () {
      yield Buffer.from('a');
      yield Buffer.from('b');
    })(),
    async () => ({ mimeType: 'image/png', type: 'image', filename: 'neu.png' }),
  );
const showing = (map: MindmapDocument, filename: string): MindmapDocument => {
  const attachment: NodeAttachment = { id: 'a1', type: 'sketch', filename, mimeType: 'image/svg+xml', createdAt: map.createdAt };
  return { ...map, nodes: { ...map.nodes, root: { ...map.nodes.root!, attachments: [attachment] } } };
};

const reset = async () => {
  realFs.rmSync(dir, { recursive: true, force: true });
  storage = new FileSystemStorage(dir);
  await storage.init();
  await storage.createMap({ id: 'm', title: 'Eins' });
};

beforeEach(async () => {
  dir = realFs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-together-test-'));
  disk.before = async () => {};
  await reset();
});
afterEach(() => realFs.rmSync(dir, { recursive: true, force: true }));

type Outcome = { ok: true; value: unknown } | { ok: false; code: string };
const outcomeOf = (work: Promise<unknown>): Promise<Outcome> =>
  work.then(
    (value) => ({ ok: true, value }) as const,
    (error: { code?: string; message: string }) => ({ ok: false, code: error.code ?? error.message }) as const,
  );

/**
 * Runs `first` once for each of its steps on the disk, and in front of this step starts `second`. That gets
 * time to end, but if it has to wait for `first`, this goes on.
 */
async function atEveryStep(
  prepare: () => Promise<void>,
  first: () => Promise<unknown>,
  second: () => Promise<unknown>,
  check: (first: Outcome, second: Outcome, where: string, secondEndedFirst: boolean) => void,
): Promise<void> {
  for (let moment = 1; ; moment++) {
    await reset();
    await prepare();
    let step = 0;
    let where = '';
    let other: Promise<Outcome> | null = null;
    let endedFirst = false;
    disk.before = async (name, file) => {
      if (++step !== moment) return;
      where = `${name} ${path.relative(dir, file)}`;
      other = outcomeOf(second());
      endedFirst = await Promise.race([other.then(() => true), new Promise<false>((resolve) => setTimeout(resolve, 25, false))]);
    };
    const result = await outcomeOf(first());
    if (!other) {
      disk.before = async () => {};
      expect(moment).toBeGreaterThan(3);
      return;
    }
    const otherResult = await (other as Promise<Outcome>);
    disk.before = async () => {};
    check(result, otherResult, where, endedFirst);
  }
}

const exists = (...parts: string[]) => realFs.existsSync(path.join(dir, ...parts));
const nothing = async () => {};

describe('two at the same time', () => {
  for (const [what, upload, filename] of [
    ['a sketch', sketch, 'neu.svg'],
    ['a photo', photo, 'neu.png'],
  ] as const) {
    it(`adding ${what} and deleting the map: no folder without a map, no image lost`, async () => {
      await atEveryStep(nothing, upload, () => storage.moveToTrash('m'), (added, deleted, where) => {
        expect(deleted.ok, where).toBe(true);
        expect(exists('m'), where).toBe(false);
        expect(exists('.trash', 'm', 'assets', filename), where).toBe(added.ok);
        if (!added.ok) expect(added.code, where).toBe('not_found');
      });
    });
  }

  it('changing a sketch and deleting the map', async () => {
    const change = () => storage.updateAsset('m', 'alt.svg', Buffer.from('<svg>neu</svg>'));
    await atEveryStep(async () => void (await sketch('alt.svg')), change, () => storage.moveToTrash('m'), (changed, deleted, where) => {
      expect(deleted.ok, where).toBe(true);
      expect(exists('m'), where).toBe(false);
      const now = realFs.readFileSync(path.join(dir, '.trash', 'm', 'assets', 'alt.svg'), 'utf8');
      expect(now, where).toBe(changed.ok ? '<svg>neu</svg>' : SVG);
      if (!changed.ok) expect(changed.code, where).toBe('not_found');
    });
  });

  it('deleting an image and saving a map that shows it again: what is saved shows it', async () => {
    const save = async () => storage.saveMap('m', showing(await storage.getMap('m'), 'alt.svg'));
    await atEveryStep(async () => void (await sketch('alt.svg')), () => storage.deleteAsset('m', 'alt.svg'), save, (deleted, saved, where, savedFirst) => {
      expect([deleted.ok, saved.ok], where).toEqual([true, true]);
      if (deleted.ok) expect(exists('m', 'assets', 'alt.svg'), where).toBe(!deleted.value);
      if (savedFirst) expect(exists('m', 'assets', 'alt.svg'), where).toBe(true);
    });
  });

  it('bringing a map back and creating one with its name: both are there', async () => {
    const trash = async () => void (await storage.moveToTrash('m'));
    const back = () => storage.restoreFromTrash('m');
    const create = () => storage.createMap({ id: 'm', title: 'Andere' });
    const check = (restored: Outcome, created: Outcome, where: string) => {
      expect(restored.ok, where).toBe(true);
      if (!created.ok) expect(created.code, where).toBe('already_exists');
      const titles = ['m', 'm-2'].filter((id) => exists(id)).map((id) => {
        const map = JSON.parse(realFs.readFileSync(path.join(dir, id, 'map.json'), 'utf8')) as MindmapDocument;
        expect(map.id, where).toBe(id);
        return map.title;
      });
      expect(titles.sort(), where).toEqual(created.ok ? ['Andere', 'Eins'] : ['Eins']);
    };
    await atEveryStep(trash, back, create, check);
    await atEveryStep(trash, create, back, (created, restored, where) => check(restored, created, where));
  });

  it('many of each: nobody waits for ever', async () => {
    const results = await Promise.all(
      Array.from({ length: 40 }, (_, i) =>
        outcomeOf(
          [
            () => sketch(),
            () => storage.deleteAsset('m', 'neu.svg'),
            async () => storage.saveMap('m', renameNode(await storage.getMap('m'), 'root', `${i}`)),
            () => storage.moveToTrash('m'),
            () => storage.restoreFromTrash('m'),
          ][i % 5]!(),
        ),
      ),
    );
    const unexpected = results.filter((result) => !result.ok && result.code !== 'not_found');
    expect(unexpected).toEqual([]);
    for (const name of realFs.readdirSync(dir)) if (!name.startsWith('.')) expect(exists(name, 'map.json')).toBe(true);
  });
});

describe('saving does not wait', () => {
  /** Holds the first step that matches until `release`. */
  const hold = (isMoment: (name: string, file: string) => boolean) => {
    let release = () => {};
    const released = new Promise<void>((resolve) => (release = resolve));
    let reached = () => {};
    const isHeld = new Promise<void>((resolve) => (reached = resolve));
    let held = false;
    disk.before = async (name, file) => {
      if (held || !isMoment(name, file)) return;
      held = true;
      reached();
      await released;
    };
    return { isHeld, release };
  };
  const save = async () => storage.saveMap('m', renameNode(await storage.getMap('m'), 'root', 'Neu'));

  it('for an image that is still arriving', async () => {
    let finish = () => {};
    const rest = new Promise<void>((resolve) => (finish = resolve));
    const upload = storage.receiveAsset(
      'm',
      'image/png',
      (async function* () {
        yield Buffer.from('a');
        await rest;
        yield Buffer.from('b');
      })(),
      async () => ({ mimeType: 'image/png', type: 'image' }),
    );
    await save();
    finish();
    await upload;
  });

  it('for a large sketch that is being written', async () => {
    await sketch('alt.svg');
    for (const write of [() => sketch(), () => storage.updateAsset('m', 'alt.svg', Buffer.from(SVG))]) {
      const { isHeld, release } = hold((name, file) => name === 'open' && file.includes('.tmp.'));
      const writing = write();
      await isHeld;
      await save();
      release();
      await writing;
    }
  });

  it('while all versions are searched for an image', async () => {
    await sketch('alt.svg');
    await save();
    const { isHeld, release } = hold((_, file) => file.includes('.history') && file.endsWith('.json'));
    const deleting = storage.deleteAsset('m', 'alt.svg');
    await isHeld;
    // Now a version shows it that was not there when the search began
    await storage.saveMap('m', showing(await storage.getMap('m'), 'alt.svg'));
    await save();
    release();
    expect(await deleting).toBe(false);
  });
});

describe('creating maps with the same title at once', () => {
  it('gives each of them a name of its own', async () => {
    const maps = await Promise.all(Array.from({ length: 12 }, () => storage.createMap({ title: 'Gleich' })));
    expect(maps.map((map) => map.id).sort()).toEqual(['gleich', ...Array.from({ length: 11 }, (_, i) => `gleich-${i + 2}`)].sort());
  });

  it('still refuses a name somebody asked for', async () => {
    const results = await Promise.all([1, 2].map(() => outcomeOf(storage.createMap({ id: 'fest' }))));
    expect(results.map((result) => (result.ok ? 'ok' : result.code)).sort()).toEqual(['already_exists', 'ok']);
  });
});
