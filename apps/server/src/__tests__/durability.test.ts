import { spawn } from 'node:child_process';
import * as realFs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { renameNode, validateDocument, type MindmapDocument } from '@mindmap/core';
import { makeMap, seeded } from '../../bench/data.js';
import { ConflictError } from '../errors.js';
import { FileSystemStorage } from '../storage.js';

/** Every step that changes the disk, in the order in which it ended. */
interface Step {
  name: 'create' | 'open' | 'write' | 'sync' | 'link' | 'rename' | 'copyFile' | 'unlink';
  file: string;
}

const disk = vi.hoisted(() => ({
  steps: [] as Array<{ name: string; file: string }>,
  /** Called before a step. May throw, then the step does not happen. */
  before: (async () => {}) as (name: string, file: string) => Promise<void>,
  /** Some network drives give every name of a file its own number. */
  hasOwnNumbers: false,
}));

vi.mock('node:fs/promises', async (importOriginal) => {
  const fs = await importOriginal<typeof import('node:fs/promises')>();
  const step = async <T>(name: string, file: string, run: () => Promise<T>): Promise<T> => {
    await disk.before(name, file);
    const result = await run();
    disk.steps.push({ name, file });
    return result;
  };
  return {
    ...fs,
    open: async (file: string, flags: string, mode?: number) => {
      const handle = await step(flags === 'wx' ? 'create' : 'open', file, () => fs.open(file, flags, mode));
      const { sync, writeFile } = handle;
      return Object.assign(handle, {
        sync: () => step('sync', file, () => sync.call(handle)),
        writeFile: (content: string) => step('write', file, () => writeFile.call(handle, content)),
      });
    },
    link: (from: string, to: string) => step('link', to, () => fs.link(from, to)),
    rename: (from: string, to: string) => step('rename', to, () => fs.rename(from, to)),
    copyFile: (from: string, to: string) => step('copyFile', to, () => fs.copyFile(from, to)),
    unlink: (file: string) => step('unlink', file, () => fs.unlink(file)),
    stat: async (file: string, options: { bigint: true }) => {
      const stat = await fs.stat(file, options);
      if (disk.hasOwnNumbers && typeof stat.ino === 'bigint' && file.includes('.history')) stat.ino += 1_000_000n;
      return stat;
    },
  };
});

const errorWith = (code: string) => Object.assign(new Error(code), { code });

let dir: string;
let storage: FileSystemStorage;
const mapFile = () => path.join(dir, 'm', 'map.json');
const historyDir = () => path.join(dir, 'm', '.history');
const readMap = (file = mapFile()) => JSON.parse(realFs.readFileSync(file, 'utf8')) as MindmapDocument;
const textOf = (map: MindmapDocument) => map.nodes[map.rootId]!.text;
/** Oldest first. */
const history = () =>
  realFs
    .readdirSync(historyDir())
    .sort()
    .map((name) => readMap(path.join(historyDir(), name)));
const save = (text: string, expected?: number) =>
  storage.saveMap('m', renameNode(readMap(), 'root', text), expected);
const leftovers = () =>
  realFs.readdirSync(dir, { recursive: true }).filter((name) => String(name).includes('.tmp.'));

beforeEach(async () => {
  dir = realFs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-durability-test-'));
  disk.before = async () => {};
  disk.hasOwnNumbers = false;
  storage = new FileSystemStorage(dir);
  await storage.init();
  await storage.createMap({ id: 'm', title: 'Eins' });
  await save('Zwei');
  disk.steps.length = 0;
});
afterEach(() => realFs.rmSync(dir, { recursive: true, force: true }));

describe('saving a map', () => {
  it.each([false, true])('keeps exactly the old file as the version (own numbers: %s)', async (hasOwnNumbers) => {
    disk.hasOwnNumbers = hasOwnNumbers;
    const count = history().length;
    // Written by somebody else, in another style. The version keeps these bytes
    const foreign = JSON.stringify({ ...readMap(), title: 'Von Hand' });
    realFs.writeFileSync(mapFile(), foreign);
    await save('Drei');
    expect(history().length).toBe(count + 1);
    const newest = realFs.readdirSync(historyDir()).sort().at(-1)!;
    expect(realFs.readFileSync(path.join(historyDir(), newest), 'utf8')).toBe(foreign);
    expect(textOf(readMap())).toBe('Drei');
    // One name each: changing the map in place must never change a version
    expect(realFs.statSync(mapFile()).nlink).toBe(1);
    expect(realFs.statSync(path.join(historyDir(), newest)).nlink).toBe(1);
  });

  const withoutLinks = async (name: string) => {
    if (name === 'link') throw errorWith('EPERM');
  };

  for (const way of ['link', 'copy', 'link with its own number']) {
    it(`survives an error at any step (${way})`, async () => {
      const canLink = way !== 'copy';
      disk.hasOwnNumbers = way === 'link with its own number';
      if (!canLink) disk.before = withoutLinks;
      await save('Drei');
      const count = disk.steps.length + (canLink ? 0 : 1);
      expect(count).toBeGreaterThan(12);

      for (const code of ['EIO', 'ENOSPC']) {
        for (let failing = 1; failing <= count; failing++) {
          const before = readMap();
          const versions = history().length;
          const next = `${code} ${failing}`;
          let step = 0;
          let failed = '';
          let previous = '';
          let isClearingUp = false;
          disk.before = async (name, file) => {
            step += 1;
            if (step === failing) {
              failed = `${name} ${path.relative(dir, file)}`;
              // Right after the link it is the link that is of no use
              isClearingUp = name === 'unlink' && previous !== 'link';
              throw errorWith(code);
            }
            previous = name;
            if (!canLink) await withoutLinks(name);
          };
          const result = await save(next, before.revision).then(
            () => 'saved',
            (error: NodeJS.ErrnoException) => error.code,
          );
          disk.before = async () => {};

          const after = readMap();
          const where = `${failed} → ${result}`;
          expect(validateDocument(after).valid, where).toBe(true);
          // Only clearing up afterwards may fail without anybody hearing of it
          expect(result, where).toBe(isClearingUp ? 'saved' : code);
          if (textOf(after) === next) {
            expect(history().at(-1), where).toEqual(before);
          } else {
            expect(after, where).toEqual(before);
            expect(history().length, where).toBe(versions);
            expect(realFs.statSync(mapFile()).nlink, where).toBe(1);
          }
          expect(leftovers(), where).toEqual([]);
        }
      }
      await save('Danach geht es weiter');
      expect(textOf(readMap())).toBe('Danach geht es weiter');
    });
  }

  it('leaves no version behind if the map fails before the version is written', async () => {
    const versions = history().length;
    disk.before = async (name, file) => {
      await withoutLinks(name);
      if (path.basename(file).startsWith('.map.json.tmp.')) throw errorWith('EIO');
      if (path.dirname(file) === historyDir()) await new Promise((resolve) => setTimeout(resolve, 20));
    };
    await expect(save('Drei')).rejects.toThrow('EIO');
    await new Promise((resolve) => setTimeout(resolve, 200));
    expect(history().length).toBe(versions);
    expect(leftovers()).toEqual([]);
  });

  it('works where folders cannot be synced, but tells about real errors', async () => {
    const failFolders = (code: string) => async (name: string, file: string) => {
      if (name === 'sync' && realFs.statSync(file).isDirectory()) throw errorWith(code);
    };
    for (const code of ['EINVAL', 'ENOTSUP']) {
      disk.before = failFolders(code);
      await save(code);
      expect(textOf(readMap())).toBe(code);
    }
    disk.before = failFolders('EIO');
    await expect(save('EIO')).rejects.toThrow('EIO');
  });

  it('copies the version if the map is a symbolic link', async () => {
    const elsewhere = path.join(dir, 'woanders.json');
    realFs.renameSync(mapFile(), elsewhere);
    realFs.symlinkSync(elsewhere, mapFile());
    await save('Drei');
    const newest = path.join(historyDir(), realFs.readdirSync(historyDir()).sort().at(-1)!);
    expect(realFs.lstatSync(newest).isFile()).toBe(true);
    expect(textOf(readMap(newest))).toBe('Zwei');
  });

  describe('while somebody else changes the file', () => {
    const edit = {
      'by replacing it': (content: string) => {
        realFs.writeFileSync(path.join(dir, 'neu'), content);
        realFs.renameSync(path.join(dir, 'neu'), mapFile());
      },
      'in place': (content: string) => realFs.writeFileSync(mapFile(), content),
    };
    /** Right before this step the other one writes, once. */
    type Moment = [when: string, isMoment: (name: string, file: string) => boolean];
    const moments: Moment[] = [
      ['before the version is kept', (name) => name === 'link'],
      ['while the new files are written', (name, file) => name === 'write' && file.includes('map.json')],
      ['when the last file is synced', (name, file) => name === 'sync' && file.includes('map.md')],
    ];
    const onlyWithOwnNumbers: Moment[] = [
      ['before the link is removed again', (name) => name === 'unlink'],
      ['before the version is copied', (name, file) => name === 'write' && file.includes('.history')],
    ];
    const cases = [
      ...moments.map(([when, isMoment]) => [when, isMoment, false] as const),
      ...[...moments, ...onlyWithOwnNumbers].map(([when, isMoment]) => [`${when}, own numbers`, isMoment, true] as const),
    ];
    const during = (isMoment: (name: string, file: string) => boolean, run: () => void) => {
      let done = false;
      disk.before = async (name, file) => {
        if (done || !isMoment(name, file)) return;
        done = true;
        run();
      };
      return () => expect(done).toBe(true);
    };

    for (const [how, write] of Object.entries(edit)) {
      for (const [when, isMoment, hasOwnNumbers] of cases) {
        it(`${how}, ${when}: nothing is lost`, async () => {
          disk.hasOwnNumbers = hasOwnNumbers;
          const mine = renameNode(readMap(), 'root', 'Meins');
          const foreign = renameNode(readMap(), 'root', 'Fremd');
          const happened = during(isMoment, () => write(JSON.stringify(foreign)));
          await storage.saveMap('m', mine, mine.revision);
          happened();
          expect(textOf(readMap())).toBe('Meins');
          expect(textOf(history().at(-1)!)).toBe('Fremd');
          expect(realFs.statSync(mapFile()).nlink).toBe(1);
          expect(leftovers()).toEqual([]);
        });

        it(`${how}, ${when}: another revision is a conflict`, async () => {
          disk.hasOwnNumbers = hasOwnNumbers;
          const mine = renameNode(readMap(), 'root', 'Meins');
          const foreign = { ...renameNode(readMap(), 'root', 'Fremd'), revision: mine.revision + 5 };
          const versions = history().length;
          const happened = during(isMoment, () => write(JSON.stringify(foreign)));
          await expect(storage.saveMap('m', mine, mine.revision)).rejects.toBeInstanceOf(ConflictError);
          happened();
          expect(readMap()).toEqual(foreign);
          expect(realFs.statSync(mapFile()).nlink).toBe(1);
          expect(history().length).toBe(versions);
          expect(leftovers()).toEqual([]);
        });
      }
    }

    it('a map that was deleted meanwhile does not come back', async () => {
      const mine = renameNode(readMap(), 'root', 'Meins');
      for (const isMoment of [moments[0]![1], moments[2]![1]]) {
        const content = realFs.readFileSync(mapFile());
        during(isMoment, () => realFs.unlinkSync(mapFile()));
        await expect(storage.saveMap('m', mine)).rejects.toThrow('Map not found.');
        expect(realFs.existsSync(mapFile())).toBe(false);
        realFs.writeFileSync(mapFile(), content);
      }
    });

    it('notices another file that was there only for a moment', async () => {
      const aside = path.join(dir, 'beiseite');
      const old = textOf(readMap());
      let happened = false;
      disk.before = async (name) => {
        if (name === 'link' && !happened) {
          happened = true;
          realFs.renameSync(mapFile(), aside);
          realFs.writeFileSync(mapFile(), JSON.stringify({ ...readMap(aside), title: 'Kurz da' }));
        } else if (realFs.existsSync(aside)) {
          realFs.renameSync(aside, mapFile());
        }
      };
      await save('Meins');
      expect(happened && !realFs.existsSync(aside)).toBe(true);
      expect(textOf(readMap())).toBe('Meins');
      expect(textOf(history().at(-1)!)).toBe(old);
      expect(history().some((version) => version.title === 'Kurz da')).toBe(false);
    });

    it('gives up if it never stops', async () => {
      let i = 0;
      disk.before = async (name) => {
        if (name === 'link') realFs.writeFileSync(mapFile(), JSON.stringify({ ...readMap(), title: `T${++i}` }));
      };
      await expect(save('Meins')).rejects.toThrow('keeps being changed');
      expect(readMap().title).toBe(`T${i}`);
    });
  });
});

describe('everything that is confirmed is on disk', () => {
  const svg = '<svg></svg>';
  /** Each new name needs a sync of its folder afterwards, each new file one of its content before that. */
  const check = (steps: Step[]) => {
    steps.forEach((step, i) => {
      if (!['rename', 'link', 'copyFile'].includes(step.name)) return;
      const folder = path.dirname(step.file);
      const isSynced = steps.slice(i + 1).some((later) => later.name === 'sync' && later.file === folder);
      expect(isSynced, `${step.name} ${step.file}`).toBe(true);
    });
    for (const { file } of steps.filter((step) => step.name === 'write')) {
      const own = steps.filter((step) => step.file === file).map((step) => step.name);
      expect(own).toEqual(['create', 'write', 'sync']);
    }
  };
  /** After the folder was moved to `target`, all of these were synced. */
  const expectSynced = (steps: Step[], target: string, folders: string[]) => {
    const moved = steps.findIndex((step) => step.name === 'rename' && step.file === target);
    expect(moved).toBeGreaterThan(-1);
    const synced = steps.slice(moved).filter((step) => step.name === 'sync').map((step) => step.file);
    expect(synced).toEqual(expect.arrayContaining(folders));
  };
  const steps = () => disk.steps.splice(0) as Step[];
  const trash = () => path.join(dir, '.trash');

  it('saving: the version before the map, the map before its text', async () => {
    await save('Drei');
    const done = steps();
    check(done);
    const at = (name: string, file: string) => done.findIndex((step) => step.name === name && step.file === file);
    const versionSynced = at('sync', historyDir());
    const mapReplaced = at('rename', mapFile());
    const textReplaced = at('rename', path.join(dir, 'm', 'map.md'));
    expect(versionSynced).toBeGreaterThan(done.findIndex((step) => step.name === 'link'));
    expect(mapReplaced).toBeGreaterThan(versionSynced);
    expect(textReplaced).toBeGreaterThan(mapReplaced);
    // What was read is synced first, it may come from somebody else
    expect(done.find((step) => step.name === 'sync')!.file).toBe(mapFile());
  });

  it('creating, copying, images, pins, trash and older versions', async () => {
    await storage.createMap({ id: 'neu', title: 'Neu' });
    let done = steps();
    check(done);
    // Its folder after everything was put in there, only then its name, and nothing twice
    expect(done.filter((step) => step.name !== 'open').slice(-3)).toMatchObject([
      { name: 'sync', file: expect.stringMatching(/\/\.new-\w+$/) },
      { name: 'rename', file: path.join(dir, 'neu') },
      { name: 'sync', file: dir },
    ]);
    expect(done.filter((step) => step.name === 'sync')).toHaveLength(4);

    const { attachment } = await storage.saveAsset('m', { mimeType: 'image/svg+xml', buffer: Buffer.from(svg), type: 'sketch' });
    check(steps());
    await storage.updateAsset('m', attachment.filename, Buffer.from(svg));
    check(steps());

    const map = readMap();
    map.nodes.root!.attachments = [attachment];
    await storage.createMap({ id: 'kopie', map });
    done = steps();
    check(done);
    const named = done.findIndex((step) => step.name === 'rename' && step.file === path.join(dir, 'kopie'));
    const copySynced = done.findIndex((step) => step.name === 'sync' && step.file.endsWith(path.join('assets', attachment.filename)));
    expect(copySynced).toBeGreaterThan(-1);
    expect(named).toBeGreaterThan(copySynced);

    await storage.setPinned('m', true);
    check(steps());
    await storage.moveToTrash('m');
    done = steps();
    // What is in it was synced before it moved
    expectSynced(done, path.join(trash(), 'm'), [trash(), dir]);
    check(done);
    await storage.restoreFromTrash('m');
    done = steps();
    check(done);
    expectSynced(done, path.join(dir, 'm'), [trash(), dir, path.join(dir, 'm')]);

    const [version] = await storage.listHistory('m');
    steps();
    await storage.restoreHistoryVersion('m', version!.versionId);
    check(steps());
  });
});

describe('a server that is killed while it saves', () => {
  /** More with MINDMAP_KILLS, e.g. 300. */
  const KILLS = Number(process.env.MINDMAP_KILLS ?? 8);

  it(
    'never leaves a broken map and keeps everything it confirmed',
    async () => {
      const random = seeded(Number(process.env.MINDMAP_KILLS_SEED ?? 1));
      realFs.rmSync(path.join(dir, 'm'), { recursive: true });
      await storage.createMap({ id: 'm', map: makeMap(random, 'm', 800, Date.now()) });
      let confirmed = 1;
      for (let i = 0; i < KILLS; i++) {
        const child = spawn(
          process.execPath,
          ['--import', 'tsx', fileURLToPath(new URL('./saveForever.ts', import.meta.url)), dir],
          { stdio: ['ignore', 'pipe', 'inherit'] },
        );
        let output = '';
        child.stdout.on('data', (chunk: Buffer) => (output += chunk.toString()));
        await new Promise((resolve) => child.stdout.once('data', resolve));
        await new Promise((resolve) => setTimeout(resolve, random() * 60));
        const gone = new Promise((resolve) => child.once('close', resolve));
        child.kill('SIGKILL');
        await gone;

        const last = Number(output.trim().split('\n').at(-1));
        expect(last).toBeGreaterThan(confirmed);
        confirmed = last;
        const map = readMap();
        expect(validateDocument(map)).toEqual({ valid: true, errors: [] });
        // One more may be in place that the child could not confirm any more
        expect([confirmed, confirmed + 1]).toContain(map.revision);
        expect(textOf(map)).toBe(`Stand ${map.revision}`);
        const versions = history();
        for (const version of versions) expect(validateDocument(version).valid).toBe(true);
        expect([map.revision - 1, map.revision]).toContain(versions.at(-1)!.revision);
        confirmed = map.revision;
      }
    },
    KILLS * 5000,
  );
});
