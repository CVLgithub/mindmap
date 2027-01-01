import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { brotliCompressSync, brotliDecompressSync, gunzipSync, gzipSync } from 'node:zlib';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { addChild, renameNode, type MindmapDocument } from '@mindmap/core';
import { buildApp } from '../app.js';
import { writeFileAtomic } from '../atomicFile.js';
import { InvalidIdError } from '../errors.js';
import { HISTORY_ALWAYS_KEPT } from '../history.js';
import { FileSystemStorage } from '../storage.js';

describe('@mindmap/server API & FileSystemStorage', () => {
  let tmpDir: string;

  beforeEach(async () => {
    tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-server-test-'));
  });

  afterEach(async () => {
    await fs.rm(tmpDir, { recursive: true, force: true });
  });

  it('writes files atomically without leaving .tmp remnants', async () => {
    const filePath = path.join(tmpDir, 'atomic-check.txt');
    await writeFileAtomic(filePath, 'hello atomic');
    expect(await fs.readFile(filePath, 'utf8')).toBe('hello atomic');

    await writeFileAtomic(filePath, 'updated atomic');
    expect(await fs.readFile(filePath, 'utf8')).toBe('updated atomic');

    const entries = await fs.readdir(tmpDir);
    expect(entries).toEqual(['atomic-check.txt']);
  });

  it('rejects path traversal and invalid IDs at both HTTP and storage layers', async () => {
    const storage = new FileSystemStorage(tmpDir);
    await storage.init();

    const traversalIds = ['..', '../secret', '.trash', '.hidden', 'a/b', 'a\\b', 'bad id', ''];
    for (const bad of traversalIds) {
      await expect(storage.getMap(bad)).rejects.toBeInstanceOf(InvalidIdError);
      await expect(storage.deleteFromTrash(bad)).rejects.toBeInstanceOf(InvalidIdError);
    }

    const app = await buildApp({ dataDir: tmpDir });
    try {
      for (const bad of ['.trash', '.hidden', 'bad id', '-leading-dash']) {
        const res = await app.inject({
          method: 'GET',
          url: `/api/maps/${encodeURIComponent(bad)}`,
        });
        expect(res.statusCode).toBe(400);
      }

      // Path-dot / encoded-slash URLs are rejected by URL normalization/router (404) or handler (400)
      for (const traversal of ['..', '../secret']) {
        const res = await app.inject({
          method: 'GET',
          url: `/api/maps/${encodeURIComponent(traversal)}`,
        });
        expect([400, 404]).toContain(res.statusCode);
      }

      for (const badBodyId of ['..', '../escape', '.trash']) {
        const postBad = await app.inject({
          method: 'POST',
          url: '/api/maps',
          payload: { id: badBodyId, title: 'Bad' },
        });
        expect(postBad.statusCode).toBe(400);
      }
    } finally {
      await app.close();
    }
  });

  it('creates, reads, lists, and updates maps while maintaining map.json, map.md, and assets/', async () => {
    const app = await buildApp({ dataDir: tmpDir });
    try {
      const health = await app.inject({ method: 'GET', url: '/api/health' });
      expect(health.statusCode).toBe(200);
      expect(health.json()).toEqual({ status: 'ok', formatVersion: 1 });

      const created = await app.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'lernplan', title: 'Lernplan' },
      });
      expect(created.statusCode).toBe(201);
      const createdMap = created.json().map as MindmapDocument;
      expect(createdMap.id).toBe('lernplan');
      expect(createdMap.revision).toBe(1);

      // Verify exact filesystem layout
      const mapDir = path.join(tmpDir, 'lernplan');
      const mapDirEntries = await fs.readdir(mapDir);
      expect(mapDirEntries).toContain('map.json');
      expect(mapDirEntries).toContain('map.md');
      expect(mapDirEntries).toContain('assets');
      expect(mapDirEntries).toContain('.history');
      expect(mapDirEntries.some((f) => f.includes('.tmp.'))).toBe(false);

      const initialMd = await fs.readFile(path.join(mapDir, 'map.md'), 'utf8');
      expect(initialMd).toContain('# Lernplan');

      // Update map with a new child task
      let modified = addChild(createdMap, createdMap.rootId, 'Kapitel 1', {
        id: 'kap1',
        task: { checked: false },
      }).doc;
      modified = addChild(modified, 'kap1', 'Übung A', {
        id: 'u1',
        task: { checked: true },
      }).doc;

      const updated = await app.inject({
        method: 'PUT',
        url: '/api/maps/lernplan',
        payload: { map: modified, expectedRevision: 1 },
      });
      expect(updated.statusCode).toBe(200);
      const savedMap = updated.json().map as MindmapDocument;
      expect(savedMap.revision).toBe(2);

      // map.md must be updated automatically
      const updatedMd = await fs.readFile(path.join(mapDir, 'map.md'), 'utf8');
      expect(updatedMd).toContain('- [ ] Kapitel 1');
      expect(updatedMd).toContain('  - [x] Übung A');

      // List maps
      const list = await app.inject({ method: 'GET', url: '/api/maps' });
      expect(list.statusCode).toBe(200);
      expect(list.json().maps).toHaveLength(1);
      expect(list.json().maps[0]).toMatchObject({
        id: 'lernplan',
        title: 'Lernplan',
        revision: 2,
        nodeCount: 3,
      });
    } finally {
      await app.close();
    }
  });

  it('returns HTTP 409 on revision conflict without overwriting server state', async () => {
    const app = await buildApp({ dataDir: tmpDir });
    try {
      const created = await app.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'konflikt', title: 'Original' },
      });
      const v1 = created.json().map as MindmapDocument;

      // Client A saves revision 1 -> becomes revision 2
      const clientA = renameNode(v1, v1.rootId, 'Client A gewinnt');
      const saveA = await app.inject({
        method: 'PUT',
        url: '/api/maps/konflikt',
        payload: { map: clientA, expectedRevision: 1 },
      });
      expect(saveA.statusCode).toBe(200);
      expect(saveA.json().map.revision).toBe(2);

      // Client B tries to save stale revision 1 -> must get 409
      const clientB = renameNode(v1, v1.rootId, 'Client B veraltet');
      const saveB = await app.inject({
        method: 'PUT',
        url: '/api/maps/konflikt',
        payload: { map: clientB, expectedRevision: 1 },
      });
      expect(saveB.statusCode).toBe(409);
      const conflictBody = saveB.json();
      expect(conflictBody.error).toBe('conflict');
      expect(conflictBody.serverRevision).toBe(2);
      expect(conflictBody.expectedRevision).toBe(1);
      expect(conflictBody.serverMap.title).toBe('Client A gewinnt');

      // Server file must remain completely untouched
      const fetched = await app.inject({ method: 'GET', url: '/api/maps/konflikt' });
      expect(fetched.json().map.title).toBe('Client A gewinnt');
      expect(fetched.json().map.revision).toBe(2);
    } finally {
      await app.close();
    }
  });

  it('handles trash lifecycle: soft delete, list, restore (incl. slug collision), and permanent delete', async () => {
    const app = await buildApp({ dataDir: tmpDir });
    try {
      await app.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'ideen', title: 'Alte Ideen' },
      });

      // Soft delete -> moves to .trash/ideen
      const delRes = await app.inject({ method: 'DELETE', url: '/api/maps/ideen' });
      expect(delRes.statusCode).toBe(200);
      expect(delRes.json().trashed.originalId).toBe('ideen');

      // Not in /api/maps anymore
      const mapsAfterDel = await app.inject({ method: 'GET', url: '/api/maps' });
      expect(mapsAfterDel.json().maps).toHaveLength(0);

      // Present in /api/trash
      const trashList = await app.inject({ method: 'GET', url: '/api/trash' });
      expect(trashList.statusCode).toBe(200);
      expect(trashList.json().items).toHaveLength(1);
      expect(trashList.json().items[0].id).toBe('ideen');

      // Can be read without restoring it
      const trashedMap = await app.inject({ method: 'GET', url: '/api/trash/ideen' });
      expect(trashedMap.json().map.title).toBe('Alte Ideen');
      const missing = await app.inject({ method: 'GET', url: '/api/trash/gibt-es-nicht' });
      expect(missing.statusCode).toBe(404);

      // Create a new map with the same ID 'ideen' to test collision-safe restore
      await app.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'ideen', title: 'Neue Ideen' },
      });

      const restoreRes = await app.inject({
        method: 'POST',
        url: '/api/trash/ideen/restore',
      });
      expect(restoreRes.statusCode).toBe(200);
      const restoredBody = restoreRes.json();
      expect(restoredBody.renamed).toBe(true);
      expect(restoredBody.map.id).toBe('ideen-2');
      expect(restoredBody.map.title).toBe('Alte Ideen');

      // Restored map has regenerated map.md and no .trash-meta.json
      const restoredEntries = await fs.readdir(path.join(tmpDir, 'ideen-2'));
      expect(restoredEntries).toContain('map.md');
      expect(restoredEntries).not.toContain('.trash-meta.json');

      // Move 'ideen-2' to trash and permanently delete it
      await app.inject({ method: 'DELETE', url: '/api/maps/ideen-2' });
      const permDel = await app.inject({ method: 'DELETE', url: '/api/trash/ideen-2' });
      expect(permDel.statusCode).toBe(200);

      const trashAfterPerm = await app.inject({ method: 'GET', url: '/api/trash' });
      expect(trashAfterPerm.json().items).toHaveLength(0);
    } finally {
      await app.close();
    }
  });

  it('thins out history versions across 25 saves and restores older versions cleanly', async () => {
    const app = await buildApp({ dataDir: tmpDir });
    try {
      const created = await app.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'versionen', title: 'Stand 1' },
      });
      let current = created.json().map as MindmapDocument;

      // Perform 25 saves -> revisions 2..26, previous revisions 1..25 snapshotted -> thinned out to 20 files
      for (let i = 2; i <= 26; i++) {
        const next = renameNode(current, current.rootId, `Stand ${i}`);
        const res = await app.inject({
          method: 'PUT',
          url: '/api/maps/versionen',
          payload: { map: next, expectedRevision: current.revision },
        });
        expect(res.statusCode).toBe(200);
        current = res.json().map as MindmapDocument;
      }

      expect(current.revision).toBe(26);

      const historyDir = path.join(tmpDir, 'versionen', '.history');
      const filesOnDisk = (await fs.readdir(historyDir)).filter((f) => f.endsWith('.json'));
      expect(filesOnDisk).toHaveLength(HISTORY_ALWAYS_KEPT);

      const histRes = await app.inject({
        method: 'GET',
        url: '/api/maps/versionen/history',
      });
      expect(histRes.statusCode).toBe(200);
      const versions = histRes.json().versions as Array<{
        versionId: string;
        revision: number;
        title: string;
        changesAfter: { removed: number; added: number; changed: number };
      }>;
      expect(versions).toHaveLength(20);
      // Sorted newest-first, the newest 10 are always there
      expect(versions.slice(0, 10).map((v) => v.revision)).toEqual([25, 24, 23, 22, 21, 20, 19, 18, 17, 16]);
      expect(versions[0]!.changesAfter).toEqual({ removed: 0, added: 0, changed: 1 });

      // Restore revision 16
      const rev16 = versions.find((v) => v.revision === 16)!;
      expect(rev16).toBeDefined();

      const restoreHist = await app.inject({
        method: 'POST',
        url: `/api/maps/versionen/history/${rev16.versionId}/restore`,
      });
      expect(restoreHist.statusCode).toBe(200);
      const restored = restoreHist.json().map as MindmapDocument;
      expect(restored.title).toBe('Stand 16');
      expect(restored.revision).toBe(27);

      // map.md reflects restored title
      const md = await fs.readFile(path.join(tmpDir, 'versionen', 'map.md'), 'utf8');
      expect(md).toContain('# Stand 16');
    } finally {
      await app.close();
    }
  });

  it('persists maps, history, and trash across full server restarts', async () => {
    const app1 = await buildApp({ dataDir: tmpDir });
    try {
      const c1 = await app1.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'persist-a', title: 'Bleibt bestehen' },
      });
      const mapA = renameNode(c1.json().map as MindmapDocument, 'root', 'Geändert vor Neustart');
      await app1.inject({
        method: 'PUT',
        url: '/api/maps/persist-a',
        payload: { map: mapA, expectedRevision: 1 },
      });

      await app1.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'persist-trash', title: 'Im Papierkorb' },
      });
      await app1.inject({ method: 'DELETE', url: '/api/maps/persist-trash' });
    } finally {
      await app1.close();
    }

    // Fresh server instance on same DATA_DIR
    const app2 = await buildApp({ dataDir: tmpDir });
    try {
      const maps = await app2.inject({ method: 'GET', url: '/api/maps' });
      expect(maps.json().maps).toHaveLength(1);
      expect(maps.json().maps[0]).toMatchObject({
        id: 'persist-a',
        title: 'Geändert vor Neustart',
        revision: 2,
      });

      const hist = await app2.inject({ method: 'GET', url: '/api/maps/persist-a/history' });
      expect(hist.json().versions).toHaveLength(1);
      expect(hist.json().versions[0].title).toBe('Bleibt bestehen');

      const trash = await app2.inject({ method: 'GET', url: '/api/trash' });
      expect(trash.json().items).toHaveLength(1);
      expect(trash.json().items[0].title).toBe('Im Papierkorb');
    } finally {
      await app2.close();
    }
  });

  it('serves SPA fallback when STATIC_DIR is configured while keeping /api 404s JSON', async () => {
    const staticDir = path.join(tmpDir, '_static');
    await fs.mkdir(staticDir, { recursive: true });
    await fs.writeFile(path.join(staticDir, 'index.html'), '<!doctype html><html><body>Mindmap SPA</body></html>');
    await fs.writeFile(path.join(staticDir, 'sw.js'), '/* service worker */');
    await fs.mkdir(path.join(staticDir, 'assets'));
    await fs.writeFile(path.join(staticDir, 'assets', 'index-abc.js'), '/* app */');

    const app = await buildApp({ dataDir: path.join(tmpDir, 'data'), staticDir });
    try {
      const spaRes = await app.inject({ method: 'GET', url: '/maps/projekt-1' });
      expect(spaRes.statusCode).toBe(200);
      expect(spaRes.body).toContain('Mindmap SPA');

      for (const url of ['/', '/index.html', '/sw.js', '/maps/projekt-1']) {
        const res = await app.inject({ method: 'GET', url });
        expect([url, res.statusCode, res.headers['cache-control']]).toEqual([url, 200, 'no-cache']);
      }
      const asset = await app.inject({ method: 'GET', url: '/assets/index-abc.js' });
      expect(asset.headers['cache-control']).toBe('public, max-age=31536000, immutable');
      const oldAsset = await app.inject({ method: 'GET', url: '/assets/index-old.js' });
      expect(oldAsset.statusCode).toBe(404);

      const api404 = await app.inject({ method: 'GET', url: '/api/does-not-exist' });
      expect(api404.statusCode).toBe(404);
      expect(api404.json()).toMatchObject({ error: 'not_found' });
    } finally {
      await app.close();
    }
  });

  it('sends the web app compressed if the build has done that', async () => {
    const staticDir = path.join(tmpDir, '_gepackt');
    await fs.mkdir(path.join(staticDir, 'assets'), { recursive: true });
    const files = { 'index.html': '<p>Seite</p>', 'assets/app-abc.js': '/* app */', 'icon.svg': '<svg></svg>' };
    for (const [name, content] of Object.entries(files)) {
      await fs.writeFile(path.join(staticDir, name), content);
      if (name === 'icon.svg') continue;
      await fs.writeFile(path.join(staticDir, `${name}.br`), brotliCompressSync(content));
      await fs.writeFile(path.join(staticDir, `${name}.gz`), gzipSync(content));
    }
    const app = await buildApp({ dataDir: path.join(tmpDir, 'data'), staticDir });
    const unpack = { br: brotliDecompressSync, gzip: gunzipSync, none: (content: Buffer) => content };
    try {
      for (const [url, name, type, cache] of [
        ['/', 'index.html', 'text/html', 'no-cache'],
        ['/index.html', 'index.html', 'text/html', 'no-cache'],
        ['/maps/projekt-1', 'index.html', 'text/html', 'no-cache'],
        ['/assets/app-abc.js', 'assets/app-abc.js', 'application/javascript', 'public, max-age=31536000, immutable'],
        ['/icon.svg', 'icon.svg', 'image/svg+xml', 'no-cache'],
      ] as const) {
        const tags = new Set<unknown>();
        for (const [accepted, sent] of [['gzip, deflate, br, zstd', 'br'], ['gzip', 'gzip'], ['identity', 'none'], [undefined, 'none']] as const) {
          const headers: Record<string, string> = accepted ? { 'accept-encoding': accepted } : {};
          const res = await app.inject({ method: 'GET', url, headers });
          const where = `${url} ${accepted}`;
          const expected = name === 'icon.svg' ? 'none' : sent;
          expect(res.statusCode, where).toBe(200);
          expect(res.headers['content-encoding'] ?? 'none', where).toBe(expected);
          expect(unpack[expected](res.rawPayload).toString(), where).toBe(files[name]);
          expect(res.headers['content-type'], where).toContain(type);
          expect(res.headers['cache-control'], where).toBe(cache);
          expect(String(res.headers.vary).toLowerCase(), where).toContain('accept-encoding');
          tags.add(res.headers.etag);
          const again = await app.inject({ method: 'GET', url, headers: { ...headers, 'if-none-match': String(res.headers.etag) } });
          expect([again.statusCode, again.headers.vary], where).toEqual([304, res.headers.vary]);
        }
        expect(tags.size, url).toBe(name === 'icon.svg' ? 1 : 3);
      }
      const gone = await app.inject({ method: 'GET', url: '/assets/app-old.js', headers: { 'accept-encoding': 'br' } });
      expect(gone.statusCode).toBe(404);
    } finally {
      await app.close();
    }
  });

  it('logs requests, but neither search terms nor the health check', async () => {
    const lines: string[] = [];
    const app = await buildApp({ dataDir: tmpDir, logger: { stream: { write: (line) => void lines.push(line) } } });
    try {
      for (const url of ['/api/search?q=geheim', '/api/paperless/search?q=geheim', '/weg?q=geheim', '/api/%?q=geheim', '/api/health']) {
        await app.inject({ method: 'GET', url });
      }
    } finally {
      await app.close();
    }
    const log = lines.join('');
    expect(log).toContain('"req":{"method":"GET","url":"/api/search","host":');
    expect(log).toContain('"statusCode":200');
    expect(log).not.toContain('geheim');
    expect(log).not.toContain('health');
  });

  it('answers a save briefly if the app asks for that, and only then', async () => {
    const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-kurz-test-'));
    const app = await buildApp({ dataDir: dir });
    const url = '/api/maps/kurz';
    const { map } = (await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'kurz', title: 'Kurz' } })).json() as { map: MindmapDocument };
    const put = (prefer: string | undefined, expectedRevision: number) =>
      app.inject({ method: 'PUT', url, headers: prefer === undefined ? {} : { prefer }, payload: { map: { ...map, extra: 'bleibt' }, expectedRevision } });
    const load = async () => (await app.inject({ method: 'GET', url })).json().map;

    let revision = 1;
    for (const prefer of ['return=minimal', 'respond-async, Return="minimal"; foo=bar']) {
      const res = await put(prefer, revision++);
      expect(res.headers['preference-applied']).toBe('return=minimal');
      const stored = await load();
      expect(res.json()).toEqual({ saved: { id: 'kurz', revision, updatedAt: stored.updatedAt, nodeCount: 1 } });
      // What the app makes of it is exactly what is on the server
      expect({ ...map, extra: 'bleibt', revision, updatedAt: res.json().saved.updatedAt }).toEqual(stored);
    }
    for (const prefer of [undefined, '', 'return=representation', 'return=minimalist', 'xreturn=minimal']) {
      const res = await put(prefer, revision++);
      expect(res.headers['preference-applied'], String(prefer)).toBeUndefined();
      expect(res.json()).toEqual({ map: await load() });
    }
    // Errors stay complete, the app needs the other version
    const conflict = await put('return=minimal', 1);
    expect([conflict.statusCode, conflict.json()]).toEqual([
      409,
      { error: 'conflict', serverMap: await load(), serverRevision: revision, expectedRevision: 1 },
    ]);
    await app.close();
    await fs.rm(dir, { recursive: true, force: true });
  });
});
