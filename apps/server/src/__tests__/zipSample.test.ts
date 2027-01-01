import { createHash } from 'node:crypto';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { unzipSync } from 'fflate';
import { afterEach, expect, it } from 'vitest';
import { makeMap, seeded } from '../../bench/data.js';
import { buildApp } from '../app.js';
import { FileSystemStorage } from '../storage.js';

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-zip-sample-'));
afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

/**
 * A small backup with invented content. The macOS build lets this test write it to MINDMAP_ZIP_SAMPLE_DIR and opens it with
 * the programs of the Mac (`.github/workflows/macos-build.yml`). Both files are only made there, never committed.
 */
it('a small backup contains every file exactly as it is in the data folder', async () => {
  const random = seeded(7);
  const noise = (length: number) => Buffer.from(Array.from({ length }, () => Math.floor(random() * 256)));
  const file = (...names: string[]) => path.join(dir, ...names);
  const write = (map: unknown, ...names: string[]) => fs.writeFileSync(file(...names), JSON.stringify(map));

  const storage = new FileSystemStorage(dir);
  for (const [id, nodes] of [['uebung', 150], ['leer', 1]] as const) {
    await storage.createMap({ id, title: id });
    const map = makeMap(seeded(nodes), id, nodes, Date.UTC(2027, 0, 1));
    map.title = 'Übung: „Größe“ & Maß 🚀';
    write(map, id, 'map.json');
    fs.writeFileSync(file(id, 'map.md'), `# ${map.title}\n`);
  }
  // Images are only packed up, this one in more than one piece
  fs.writeFileSync(file('uebung', 'assets', 'foto.png'), noise(70_000));
  fs.writeFileSync(file('uebung', 'assets', 'klein.jpg'), noise(500));
  fs.writeFileSync(file('uebung', 'assets', 'leer.png'), '');
  fs.writeFileSync(file('uebung', 'assets', 'skizze.svg'), `<svg>${'<path d="M0 0h1"/>'.repeat(6_000)}</svg>`);
  await storage.setPinned('uebung', true);

  // From the files themselves, so that it does not depend on the archive
  const sumOf = (content: Uint8Array) => createHash('sha256').update(content).digest('hex');
  const sums = fs
    .readdirSync(dir, { recursive: true, encoding: 'utf8' })
    .filter((name) => fs.statSync(file(name)).isFile())
    .map((name) => `${sumOf(fs.readFileSync(file(name)))}  ${name}\n`)
    .sort();
  expect(sums).toHaveLength(9);

  const app = await buildApp({ dataDir: dir });
  const archive = (await app.inject({ url: '/api/export/zip' })).rawPayload;
  await app.close();
  expect(Object.entries(unzipSync(archive)).map(([name, content]) => `${sumOf(content)}  ${name}\n`).sort()).toEqual(sums);

  const sample = process.env.MINDMAP_ZIP_SAMPLE_DIR;
  if (sample) {
    fs.mkdirSync(sample, { recursive: true });
    fs.writeFileSync(path.join(sample, 'mindmaps-backup.zip'), archive);
    fs.writeFileSync(path.join(sample, 'sha256sums.txt'), sums.join(''));
  }
});
