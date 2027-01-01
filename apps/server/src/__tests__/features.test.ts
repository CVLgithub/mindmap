import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { unzipSync, strFromU8 } from 'fflate';
import {
  addChild,
  addCrossLink,
  renameNode,
  setNodeNote,
  type MindmapDocument,
} from '@mindmap/core';
import { buildApp } from '../app.js';

function createMultipartBody(
  boundary: string,
  filename: string,
  mimeType: string,
  fileContent: Buffer,
  fields: Record<string, string> = {},
): Buffer {
  const chunks: Buffer[] = [];

  for (const [key, value] of Object.entries(fields)) {
    chunks.push(
      Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="${key}"\r\n\r\n${value}\r\n`,
        'utf8',
      ),
    );
  }

  chunks.push(
    Buffer.from(
      `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="${filename}"\r\nContent-Type: ${mimeType}\r\n\r\n`,
      'utf8',
    ),
  );
  chunks.push(fileContent);
  chunks.push(Buffer.from(`\r\n--${boundary}--\r\n`, 'utf8'));
  return Buffer.concat(chunks);
}

describe('Etappe 3–5 Server Features (Assets, Paperless, Search, ZIP, History Preview, Import/Export)', () => {
  let tmpDir: string;

  beforeEach(async () => {
    tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-features-test-'));
  });

  afterEach(async () => {
    await fs.rm(tmpDir, { recursive: true, force: true });
  });

  describe('images belong to their map', () => {
    const svg = '<svg xmlns="http://www.w3.org/2000/svg"><circle cx="5" cy="5" r="4"/></svg>';
    let app: Awaited<ReturnType<typeof buildApp>>;

    const post = async (url: string, payload: Record<string, unknown>) => {
      const res = await app.inject({ method: 'POST', url, payload });
      expect(res.statusCode).toBe(201);
      return res.json();
    };
    const save = async (map: MindmapDocument): Promise<MindmapDocument> => {
      const res = await app.inject({
        method: 'PUT',
        url: `/api/maps/${map.id}`,
        payload: { map, expectedRevision: map.revision },
      });
      expect(res.statusCode).toBe(200);
      return res.json().map;
    };
    const image = (mapId: string, filename: string) =>
      app.inject({ method: 'GET', url: `/api/maps/${mapId}/assets/${filename}` });
    const remove = (mapId: string, filename: string) =>
      app.inject({ method: 'DELETE', url: `/api/maps/${mapId}/assets/${filename}` });

    /** A map with one image on the root node, and a second file that no node shows. */
    const mapWithImage = async (): Promise<MindmapDocument> => {
      const { map } = await post('/api/maps', { id: 'physik', title: 'Physik' });
      const { attachment } = await post('/api/maps/physik/assets', { svg, filename: 'pendel.svg' });
      await post('/api/maps/physik/assets', { svg, filename: 'lose.svg' });
      map.nodes[map.rootId].attachments = [attachment];
      return save(map);
    };

    beforeEach(async () => {
      app = await buildApp({ dataDir: tmpDir });
    });
    afterEach(() => app.close());

    it('a copy of a map has its own copies of the images it shows', async () => {
      const source = await mapWithImage();
      const { map: copy } = await post('/api/maps', { title: 'Physik (Kopie)', map: source });
      expect(copy.id).not.toBe('physik');
      expect((await image(copy.id, 'pendel.svg')).body).toBe(svg);
      expect((await image(copy.id, 'lose.svg')).statusCode).toBe(404);

      // Independent: changing or deleting the original leaves the copy alone
      await app.inject({
        method: 'PUT',
        url: '/api/maps/physik/assets/pendel.svg',
        payload: { svg: '<svg></svg>' },
      });
      const { trashed } = (await app.inject({ method: 'DELETE', url: '/api/maps/physik' })).json();
      await app.inject({ method: 'DELETE', url: `/api/trash/${trashed.id}` });
      expect((await image(copy.id, 'pendel.svg')).body).toBe(svg);
    });

    it('a map saved again after it was deleted elsewhere gets its images from the trash', async () => {
      const source = await mapWithImage();
      await app.inject({ method: 'DELETE', url: '/api/maps/physik' });
      const { map: copy } = await post('/api/maps', { title: 'Physik', map: source });
      expect((await image(copy.id, 'pendel.svg')).body).toBe(svg);
    });

    it('a copy works although a file or the whole source is missing', async () => {
      const source = await mapWithImage();
      await fs.unlink(path.join(tmpDir, 'physik', 'assets', 'pendel.svg'));
      const { map: copy } = await post('/api/maps', { title: 'Kopie', map: source });
      expect((await image(copy.id, 'pendel.svg')).statusCode).toBe(404);
      const { map: other } = await post('/api/maps', {
        title: 'Fremd',
        map: { ...source, id: 'nie-gesehen' },
      });
      expect(Object.keys(other.nodes)).toEqual(Object.keys(source.nodes));
    });

    it('keeps a file while the map or an older version shows it, for undo and history', async () => {
      const map = await mapWithImage();
      expect((await remove('physik', 'pendel.svg')).json()).toEqual({
        deleted: 'pendel.svg',
        kept: true,
      });
      map.nodes[map.rootId]!.attachments = [];
      await save(map);
      expect((await remove('physik', 'pendel.svg')).json().kept).toBe(true);
      expect((await image('physik', 'pendel.svg')).body).toBe(svg);

      expect((await remove('physik', 'lose.svg')).json()).toEqual({
        deleted: 'lose.svg',
        kept: false,
      });
      expect((await image('physik', 'lose.svg')).statusCode).toBe(404);
    });
  });

  it('explains in German why an image is not accepted', async () => {
    const app = await buildApp({ dataDir: tmpDir });
    try {
      await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'fotos', title: 'Fotos' } });
      const upload = async (filename: string, mimeType: string, bytes = Buffer.from('x')) => {
        const boundary = '----MindmapTestBoundary7MA4YWxkTrZu0gW';
        const res = await app.inject({
          method: 'POST',
          url: '/api/maps/fotos/assets',
          headers: { 'content-type': `multipart/form-data; boundary=${boundary}` },
          payload: createMultipartBody(boundary, filename, mimeType, bytes, {}),
        });
        return [res.statusCode, res.json().message];
      };
      const heic = [400, 'HEIC wird nicht unterstützt. Bitte als JPEG sichern.'];
      expect(await upload('IMG_0001.HEIC', 'image/heic')).toEqual(heic);
      expect(await upload('IMG_0001.heif', 'application/octet-stream')).toEqual(heic);
      expect(await upload('scan.tiff', 'image/tiff')).toEqual([
        400,
        'Dieses Format wird nicht unterstützt. Möglich sind PNG, JPEG, WebP, GIF und SVG.',
      ]);
      expect(await upload('gross.png', 'image/png', Buffer.alloc(15 * 1024 * 1024 + 1))).toEqual([
        413,
        'Die Datei ist größer als 15 MB.',
      ]);
    } finally {
      await app.close();
    }
  });

  it('says in German with its own code that an import does not fit', async () => {
    const app = await buildApp({ dataDir: tmpDir });
    try {
      const post = async (url: string, payload: object) => {
        const res = await app.inject({ method: 'POST', url, payload });
        return [res.statusCode, res.json().error, res.json().message];
      };
      expect(await post('/api/import/markdown', { markdown: 'x'.repeat(16 * 1024 * 1024) })).toEqual([
        413,
        'body_too_large',
        'Das ist zu groß. Der Server nimmt höchstens 16 MB an.',
      ]);
      expect(await post('/api/import/freeplane', { xml: '<html></html>' })).toEqual([
        400,
        'not_freeplane',
        'Die Datei ist beschädigt oder keine Freeplane-Karte.',
      ]);
    } finally {
      await app.close();
    }
  });

  it('uploads images via multipart, saves & updates SVG sketches, serves headers, blocks traversal, and deletes assets', async () => {
    const app = await buildApp({ dataDir: tmpDir });
    try {
      await app.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'physik', title: 'Physik' },
      });

      // 1. Multipart PNG image upload
      const pngBytes = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x01]);
      const boundary = '----MindmapTestBoundary7MA4YWxkTrZu0gW';
      const body = createMultipartBody(boundary, 'kraftpfeile.png', 'image/png', pngBytes, {
        width: '320',
        height: '200',
        alt: 'Kräftediagramm',
      });

      const uploadRes = await app.inject({
        method: 'POST',
        url: '/api/maps/physik/assets',
        headers: { 'content-type': `multipart/form-data; boundary=${boundary}` },
        payload: body,
      });
      expect(uploadRes.statusCode).toBe(201);
      const uploaded = uploadRes.json();
      expect(uploaded.attachment).toMatchObject({
        type: 'image',
        filename: 'kraftpfeile.png',
        mimeType: 'image/png',
        width: 320,
        height: 200,
        alt: 'Kräftediagramm',
      });
      expect(uploaded.url).toBe('/api/maps/physik/assets/kraftpfeile.png');

      // Read image back with proper headers
      const getImg = await app.inject({
        method: 'GET',
        url: '/api/maps/physik/assets/kraftpfeile.png',
      });
      expect(getImg.statusCode).toBe(200);
      expect(getImg.headers['content-type']).toBe('image/png');
      expect(getImg.headers['cache-control']).toBe('private, max-age=60');
      expect(getImg.headers['x-content-type-options']).toBe('nosniff');
      expect(Buffer.compare(getImg.rawPayload, pngBytes)).toBe(0);

      // Cannot overwrite PNG via PUT (only SVG sketches allowed)
      const putPng = await app.inject({
        method: 'PUT',
        url: '/api/maps/physik/assets/kraftpfeile.png',
        payload: { svg: '<svg></svg>' },
      });
      expect(putPng.statusCode).toBe(400);

      // 2. Save SVG sketch via JSON
      const svgV1 = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><path d="M10 10 L90 90"/></svg>';
      const sketchRes = await app.inject({
        method: 'POST',
        url: '/api/maps/physik/assets',
        payload: {
          type: 'sketch',
          svg: svgV1,
          filename: 'pendel.svg',
          width: 400,
          height: 300,
          alt: 'Fadenpendel',
        },
      });
      expect(sketchRes.statusCode).toBe(201);
      expect(sketchRes.json().attachment).toMatchObject({
        type: 'sketch',
        filename: 'pendel.svg',
        mimeType: 'image/svg+xml',
      });

      // Update SVG sketch via JSON and via raw image/svg+xml
      const svgV2 = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><circle cx="50" cy="50" r="20"/></svg>';
      const putSketchJson = await app.inject({
        method: 'PUT',
        url: '/api/maps/physik/assets/pendel.svg',
        payload: { svg: svgV2 },
      });
      expect(putSketchJson.statusCode).toBe(200);

      const getSvg = await app.inject({
        method: 'GET',
        url: '/api/maps/physik/assets/pendel.svg',
      });
      expect(getSvg.statusCode).toBe(200);
      expect(getSvg.headers['content-type']).toBe('image/svg+xml');
      expect(getSvg.headers['cache-control']).toBe('no-cache');
      expect(getSvg.headers['x-content-type-options']).toBe('nosniff');
      expect(getSvg.body).toBe(svgV2);

      const svgV3 = '<svg xmlns="http://www.w3.org/2000/svg"><line x1="0" y1="0" x2="10" y2="10"/></svg>';
      const putSketchRaw = await app.inject({
        method: 'PUT',
        url: '/api/maps/physik/assets/pendel.svg',
        headers: { 'content-type': 'image/svg+xml' },
        payload: svgV3,
      });
      expect(putSketchRaw.statusCode).toBe(200);
      const getSvg3 = await app.inject({
        method: 'GET',
        url: '/api/maps/physik/assets/pendel.svg',
      });
      expect(getSvg3.body).toBe(svgV3);

      // 3. Path traversal rejection on asset filenames
      for (const badFile of ['.hidden.png', 'foo..bar.png']) {
        const badRes = await app.inject({
          method: 'GET',
          url: `/api/maps/physik/assets/${encodeURIComponent(badFile)}`,
        });
        expect(badRes.statusCode).toBe(400);
      }

      // 4. Delete asset
      const delRes = await app.inject({
        method: 'DELETE',
        url: '/api/maps/physik/assets/pendel.svg',
      });
      expect(delRes.statusCode).toBe(200);

      const getDeleted = await app.inject({
        method: 'GET',
        url: '/api/maps/physik/assets/pendel.svg',
      });
      expect(getDeleted.statusCode).toBe(404);
    } finally {
      await app.close();
    }
  });

  it('proxies Paperless-ngx read-only with taxonomy caching, graceful offline degradation, and zero token leaks', async () => {
    const mockPaperlessAuth = ['unit', 'test', 'auth', '001'].join('-');
    const seenRequests: Array<{ url: string; method: string; auth: string | null }> = [];

    const mockFetch: typeof fetch = async (input, init) => {
      const url = typeof input === 'string' ? input : input.toString();
      const method = init?.method ?? 'GET';
      const headers = new Headers(init?.headers);
      seenRequests.push({ url, method, auth: headers.get('Authorization') });

      if (url.includes('/api/correspondents/')) {
        return new Response(
          JSON.stringify({ results: [{ id: 10, name: 'Uni Physik-Fakultät' }] }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        );
      }
      if (url.includes('/api/document_types/')) {
        return new Response(
          JSON.stringify({ results: [{ id: 3, name: 'Übungsblatt' }] }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        );
      }
      if (url.includes('/api/documents/')) {
        return new Response(
          JSON.stringify({
            results: [
              {
                id: 77,
                title: 'Übungsblatt 4 – Mechanik',
                correspondent: 10,
                document_type: 3,
                created: '2026-11-12T00:00:00Z',
              },
            ],
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        );
      }
      return new Response('Not found', { status: 404 });
    };

    const app = await buildApp({
      dataDir: tmpDir,
      paperless: {
        baseUrl: 'https://paperless.pi/',
        token: mockPaperlessAuth,
        fetchFn: mockFetch,
      },
    });
    try {
      const status = await app.inject({ method: 'GET', url: '/api/paperless/status' });
      expect(status.statusCode).toBe(200);
      expect(status.json()).toEqual({
        configured: true,
        reachable: true,
        baseUrl: 'https://paperless.pi',
      });
      expect(status.body).not.toContain(mockPaperlessAuth);

      const search1 = await app.inject({
        method: 'GET',
        url: '/api/paperless/search?q=Mechanik',
      });
      expect(search1.statusCode).toBe(200);
      expect(search1.json()).toEqual({
        configured: true,
        reachable: true,
        baseUrl: 'https://paperless.pi',
        results: [
          {
            documentId: 77,
            title: 'Übungsblatt 4 – Mechanik',
            correspondent: 'Uni Physik-Fakultät',
            documentType: 'Übungsblatt',
            created: '2026-11-12T00:00:00Z',
            detailsUrl: 'https://paperless.pi/documents/77/details',
          },
        ],
      });
      expect(search1.body).not.toContain(mockPaperlessAuth);

      // Second search must reuse cached taxonomies (no extra correspondent/document_type fetches)
      const countBefore = seenRequests.length;
      const search2 = await app.inject({
        method: 'GET',
        url: '/api/paperless/search?q=',
      });
      expect(search2.statusCode).toBe(200);
      expect(seenRequests.length - countBefore).toBe(1);
      expect(seenRequests.every((r) => r.method === 'GET')).toBe(true);
      expect(seenRequests.every((r) => r.auth === `Token ${mockPaperlessAuth}`)).toBe(true);
    } finally {
      await app.close();
    }

    // Offline / timeout graceful degradation (must never crash app or leak token)
    const offlineApp = await buildApp({
      dataDir: tmpDir,
      paperless: {
        baseUrl: 'https://paperless.pi',
        token: mockPaperlessAuth,
        fetchFn: async () => {
          const err = new Error('connect ECONNREFUSED');
          (err as { code?: string }).code = 'ECONNREFUSED';
          throw err;
        },
      },
    });
    try {
      const offStatus = await offlineApp.inject({ method: 'GET', url: '/api/paperless/status' });
      expect(offStatus.statusCode).toBe(200);
      expect(offStatus.json().configured).toBe(true);
      expect(offStatus.json().reachable).toBe(false);
      expect(offStatus.body).not.toContain(mockPaperlessAuth);

      const offSearch = await offlineApp.inject({
        method: 'GET',
        url: '/api/paperless/search?q=Rechnung',
      });
      expect(offSearch.statusCode).toBe(200);
      expect(offSearch.json().reachable).toBe(false);
      expect(offSearch.json().results).toEqual([]);
      expect(offSearch.body).not.toContain(mockPaperlessAuth);
    } finally {
      await offlineApp.close();
    }

    // Unconfigured (no token)
    const unconfiguredApp = await buildApp({ dataDir: tmpDir });
    try {
      const st = await unconfiguredApp.inject({ method: 'GET', url: '/api/paperless/status' });
      expect(st.statusCode).toBe(200);
      expect(st.json()).toEqual({
        configured: false,
        reachable: false,
        baseUrl: 'https://paperless.pi',
      });
    } finally {
      await unconfiguredApp.close();
    }
  });

  it('indexes all maps in memory, updates live, rebuilds from disk, and exports complete ZIP + history preview + import/export', async () => {
    const app = await buildApp({ dataDir: tmpDir });
    try {
      // Create Map 1 with nodes, notes, cross-links, paperless link, and an SVG asset
      const c1 = await app.inject({
        method: 'POST',
        url: '/api/maps',
        payload: { id: 'mechanik', title: 'Mechanik I' },
      });
      let map1 = c1.json().map as MindmapDocument;
      map1 = addChild(map1, map1.rootId, 'Impulserhaltung', { id: 'imp' }).doc;
      map1 = setNodeNote(map1, 'imp', 'Wichtig für elastische Stöße');
      map1 = addChild(map1, map1.rootId, 'Energieerhaltung', { id: 'ene' }).doc;
      map1 = addCrossLink(map1, 'imp', 'ene', 'Stoßrechnung').doc;
      map1 = {
        ...map1,
        nodes: {
          ...map1.nodes,
          ene: {
            ...map1.nodes.ene!,
            paperlessLinks: [
              {
                documentId: 12,
                title: 'Skript Thermodynamik & Energie',
                correspondent: 'Prof. Müller',
                documentType: 'Skript',
              },
            ],
          },
        },
      };

      const saved1 = await app.inject({
        method: 'PUT',
        url: '/api/maps/mechanik',
        payload: { map: map1, expectedRevision: 1 },
      });
      expect(saved1.statusCode).toBe(200);

      // Save an asset on map1 so ZIP export includes it
      await app.inject({
        method: 'POST',
        url: '/api/maps/mechanik/assets',
        payload: {
          type: 'sketch',
          filename: 'stoss.svg',
          svg: '<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10"/></svg>',
        },
      });

      // Global search across node text, note, crossLink, and paperless link
      const sNode = await app.inject({ method: 'GET', url: '/api/search?q=Impulserhaltung' });
      expect(sNode.statusCode).toBe(200);
      expect(sNode.json().results[0]).toMatchObject({
        mapId: 'mechanik',
        nodeId: 'imp',
        matchType: 'node',
        breadcrumb: ['Mechanik I', 'Impulserhaltung'],
      });

      const sNote = await app.inject({ method: 'GET', url: '/api/search?q=elastische' });
      expect(sNote.json().results.some((r: { matchType: string }) => r.matchType === 'note')).toBe(true);

      const sLink = await app.inject({ method: 'GET', url: '/api/search?q=Stoßrechnung' });
      expect(sLink.json().results.some((r: { matchType: string }) => r.matchType === 'crossLink')).toBe(true);

      const sPaperless = await app.inject({ method: 'GET', url: '/api/search?q=Thermodynamik' });
      expect(sPaperless.json().results.some((r: { matchType: string }) => r.matchType === 'paperless')).toBe(true);

      // Rebuild search index from disk
      const rebuild = await app.inject({ method: 'POST', url: '/api/search/rebuild' });
      expect(rebuild.statusCode).toBe(200);
      expect(rebuild.json()).toEqual({ indexedMaps: 1, indexedNodes: 3 });

      // History preview endpoint (GET /api/maps/:id/history/:versionId)
      const histList = await app.inject({ method: 'GET', url: '/api/maps/mechanik/history' });
      expect(histList.json().versions).toHaveLength(1);
      const v1Id = histList.json().versions[0].versionId as string;

      const histPreview = await app.inject({
        method: 'GET',
        url: `/api/maps/mechanik/history/${v1Id}`,
      });
      expect(histPreview.statusCode).toBe(200);
      expect(histPreview.json().map.revision).toBe(1);
      expect(Object.keys(histPreview.json().map.nodes)).toHaveLength(1);

      // Export Markdown & Freeplane endpoints + Re-Import endpoints
      const expMd = await app.inject({
        method: 'GET',
        url: '/api/maps/mechanik/export/markdown',
      });
      expect(expMd.statusCode).toBe(200);
      expect(expMd.headers['content-type']).toContain('text/markdown');
      expect(expMd.headers['content-disposition']).toBe(
        `attachment; filename="mechanik-i.md"; filename*=UTF-8''Mechanik%20I.md`,
      );
      expect(expMd.body).toContain('# Mechanik I');

      const impMd = await app.inject({
        method: 'POST',
        url: '/api/import/markdown',
        payload: { markdown: expMd.body, id: 'mechanik-md-import' },
      });
      expect(impMd.statusCode).toBe(201);
      expect(impMd.json().map.id).toBe('mechanik-md-import');
      expect(Object.keys(impMd.json().map.nodes)).toHaveLength(3);

      const expMm = await app.inject({
        method: 'GET',
        url: '/api/maps/mechanik/export/freeplane',
      });
      expect(expMm.statusCode).toBe(200);
      expect(expMm.headers['content-type']).toContain('application/xml');
      expect(expMm.body).toContain('<map version="freeplane 1.11.5">');

      const impMm = await app.inject({
        method: 'POST',
        url: '/api/import/freeplane',
        payload: { xml: expMm.body, id: 'mechanik-mm-import' },
      });
      expect(impMm.statusCode).toBe(201);
      expect(impMm.json().map.id).toBe('mechanik-mm-import');
      expect(Object.keys(impMm.json().map.nodes)).toHaveLength(3);

      // ZIP export: unpack with fflate and verify all active maps + assets are present
      const zipRes = await app.inject({ method: 'GET', url: '/api/export/zip' });
      expect(zipRes.statusCode).toBe(200);
      expect(zipRes.headers['content-type']).toBe('application/zip');
      expect(zipRes.headers['content-disposition']).toContain('mindmaps-backup.zip');

      const unpacked = unzipSync(new Uint8Array(zipRes.rawPayload));
      expect(unpacked['mechanik/map.json']).toBeDefined();
      expect(unpacked['mechanik/map.md']).toBeDefined();
      expect(unpacked['mechanik/assets/stoss.svg']).toBeDefined();
      expect(unpacked['mechanik-md-import/map.json']).toBeDefined();
      expect(unpacked['mechanik-mm-import/map.json']).toBeDefined();
      expect(strFromU8(unpacked['mechanik/assets/stoss.svg']!)).toContain('<svg');
      expect(JSON.parse(strFromU8(unpacked['mechanik/map.json']!)).title).toBe('Mechanik I');

      // Deleting a map removes it from search index
      const renamed = renameNode(saved1.json().map as MindmapDocument, 'root', 'Mechanik Umbenannt');
      await app.inject({
        method: 'PUT',
        url: '/api/maps/mechanik',
        payload: { map: renamed, expectedRevision: 2 },
      });
      await app.inject({ method: 'DELETE', url: '/api/maps/mechanik' });

      const afterDeleteSearch = await app.inject({
        method: 'GET',
        url: '/api/search?q=Umbenannt',
      });
      expect(afterDeleteSearch.json().results).toEqual([]);
    } finally {
      await app.close();
    }
  });
});
