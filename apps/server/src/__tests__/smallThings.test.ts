import { spawn } from 'node:child_process';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { renameNode } from '@mindmap/core';
import { buildApp } from '../app.js';
import { FileSystemStorage } from '../storage.js';

let dir: string;
beforeEach(() => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-small-test-'));
});
afterEach(() => {
  fs.chmodSync(dir, 0o755);
  fs.rmSync(dir, { recursive: true, force: true });
});

type App = Awaited<ReturnType<typeof buildApp>>;

describe('the same at the same time', () => {
  const toTrash = async (app: App): Promise<void> => void (await app.inject({ method: 'DELETE', url: '/api/maps/m' }));
  it.each([
    ['deleting', async (_app: App): Promise<void> => {}, 'DELETE', '/api/maps/m'],
    ['deleting for good', toTrash, 'DELETE', '/api/trash/m'],
    ['restoring', toTrash, 'POST', '/api/trash/m/restore'],
  ] as const)('%s works once, and the others get to know that it is gone', async (_, prepare, method, url) => {
    const app = await buildApp({ dataDir: dir });
    for (let round = 0; round < 10; round++) {
      await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'm' } });
      await prepare(app);
      const answers = await Promise.all(Array.from({ length: 4 }, () => app.inject({ method, url })));
      expect(answers.map((answer) => answer.statusCode).sort()).toEqual([200, 404, 404, 404]);
      fs.rmSync(path.join(dir, 'm'), { recursive: true, force: true });
      fs.rmSync(path.join(dir, '.trash'), { recursive: true, force: true });
    }
    await app.close();
  });

  it('a map can be deleted for good while it is still on its way to the trash', async () => {
    const app = await buildApp({ dataDir: dir });
    for (let round = 0; round < 20; round++) {
      await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'm' } });
      let isDeleting = true;
      const deleting = app.inject({ method: 'DELETE', url: '/api/maps/m' }).finally(() => (isDeleting = false));
      const found = new Set<number>();
      do found.add((await app.inject({ method: 'DELETE', url: '/api/trash/m' })).statusCode);
      while (isDeleting || !found.has(200));
      expect([(await deleting).statusCode, ...[...found].sort()]).toEqual([200, 200, 404].slice(0, found.size + 1));
      expect(fs.readdirSync(path.join(dir, '.trash'))).toEqual([]);
    }
    await app.close();
  });
});

describe('a copied folder in the trash', () => {
  it('has its own id in the preview', async () => {
    const storage = new FileSystemStorage(dir);
    await storage.createMap({ id: 'm', title: 'M' });
    fs.cpSync(path.join(dir, 'm'), path.join(dir, 'kopie'), { recursive: true });
    const { id } = await storage.moveToTrash('kopie');
    expect((await storage.getTrashedMap(id)).id).toBe('kopie');
    fs.unlinkSync(path.join(dir, '.trash', id, '.trash-meta.json'));
    expect((await storage.getTrashedMap(id)).id).toBe('m');
  });
});

describe('after a crash while saving', () => {
  const mapFile = () => path.join(dir, 'm', 'map.json');
  const versions = () => fs.readdirSync(path.join(dir, 'm', '.history')).map((name) => path.join(dir, 'm', '.history', name));

  it('the current map and its version become two files again', async () => {
    const storage = new FileSystemStorage(dir);
    const map = await storage.createMap({ id: 'm', title: 'M' });
    await storage.saveMap('m', renameNode(map, map.rootId, 'Zwei'));
    // It has happened right before the new map got its name
    const same = path.join(dir, 'm', '.history', 'rev-000002-1767225600000-0001-abcd.json');
    fs.linkSync(mapFile(), same);
    const before = fs.readFileSync(same, 'utf8');
    const others = versions().filter((file) => file !== same).map((file) => fs.statSync(file).ino);

    await storage.separateVersions();
    expect(fs.statSync(same).ino).not.toBe(fs.statSync(mapFile()).ino);
    expect([fs.readFileSync(same, 'utf8'), fs.readFileSync(mapFile(), 'utf8')]).toEqual([before, before]);
    expect(versions().filter((file) => file !== same).map((file) => fs.statSync(file).ino)).toEqual(others);
    // Somebody changes the file from outside, as an editor does it
    fs.writeFileSync(mapFile(), before.replace('Zwei', 'Drei'));
    expect(fs.readFileSync(same, 'utf8')).toBe(before);
  });

  it('a backup made of links is left alone', async () => {
    const storage = new FileSystemStorage(dir);
    await storage.createMap({ id: 'm' });
    const backup = path.join(dir, 'sicherung.json');
    fs.linkSync(mapFile(), backup);
    await storage.separateVersions();
    expect(fs.statSync(backup).ino).toBe(fs.statSync(mapFile()).ino);
  });
});

describe.skipIf(process.getuid?.() === 0)('a data folder that belongs to somebody else', () => {
  it('ends the server with the reason and what to do', async () => {
    fs.chmodSync(dir, 0o555);
    const child = spawn(process.execPath, ['--import', 'tsx', fileURLToPath(new URL('../index.ts', import.meta.url))], {
      env: { PATH: process.env.PATH, PORT: '0', HOST: '127.0.0.1', DATA_DIR: dir },
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let output = '';
    for (const stream of [child.stdout, child.stderr]) stream.on('data', (chunk: Buffer) => (output += chunk.toString()));
    const code = await new Promise((resolve) => child.once('close', resolve));
    expect(code).toBe(1);
    expect(output).toContain(`Der Datenordner ${dir} ist für den Server nicht beschreibbar (EACCES).`);
    expect(output).toContain(`chown -R ${process.getuid!()}`);
    expect(output).not.toContain('    at ');
  }, 30_000);
});
