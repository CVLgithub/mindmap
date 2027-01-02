import * as fs from 'node:fs';
import * as path from 'node:path';
import multipart, { type Multipart, type MultipartValue } from '@fastify/multipart';
import fastifyStatic from '@fastify/static';
import Fastify, { type FastifyInstance, type FastifyRequest } from 'fastify';
import {
  FORMAT_VERSION,
  TooDeepError,
  exportToFreeplaneXml,
  generateMarkdown,
  importFromFreeplaneXml,
  parseMarkdownToMindmap,
  slugifyTitle,
  type MindmapDocument,
} from '@mindmap/core';
import {
  AlreadyExistsError,
  ConflictError,
  InvalidIdError,
  NotFoundError,
  TooLargeForHeapError,
  ValidationError,
} from './errors.js';
import { enforceAllowedHosts } from './allowedHosts.js';
import { compressJson, varyByEncoding } from './compress.js';
import { etagOf, isKnown } from './etag.js';
import { keepOutForeignPages } from './foreignPages.js';
import { COPIES_OF_SKETCH, HeapRoom, SMALL_BODY_BYTES, heapNeededFor, heapNeededForImport } from './heapRoom.js';
import { LiveSearch } from './liveSearch.js';
import { PaperlessClient, type PaperlessConfig } from './paperless.js';
import { ASSET_TOO_LARGE_MESSAGE, FileSystemStorage, MAX_ASSET_BYTES } from './storage.js';
import { zipStream } from './zip.js';

/** For large mindmaps and SVG sketches. */
export const MAX_BODY_BYTES = 16 * 1024 * 1024;
const ASSET_POLICY =
  "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; frame-ancestors 'self'; sandbox";
/** Part of every ETag of a map. Count it up if the answer ever looks different for the same file. */
const MAP_ANSWER = 'map3';
const BODY_TOO_LARGE_MESSAGE = 'Das ist zu groß. Der Server nimmt höchstens 16 MB an.';

export interface BuildAppOptions {
  dataDir: string;
  staticDir?: string;
  /** A stream takes the log instead of the output of the process. */
  logger?: boolean | { stream: { write: (line: string) => void } };
  paperless?: PaperlessConfig;
  /** Allowed HTTP `Host` names (comma-separated string or list). Defaults to `mindmap.pi`. */
  allowedHosts?: string | readonly string[];
  /** For tests. Normally as large as the heap of the process allows. */
  heapRoom?: HeapRoom;
}

/** Like Fastify does it, but without what somebody searched for. */
function loggedRequest({ method, url, host, ip, socket }: FastifyRequest) {
  return { method, url: url.split('?', 1)[0], host, remoteAddress: ip, remotePort: socket?.remotePort };
}

function readMultipartField(
  fields: Record<string, unknown> | undefined,
  key: string,
): string | undefined {
  if (!fields) return undefined;
  const raw = fields[key];
  if (!raw) return undefined;
  const candidate = Array.isArray(raw) ? raw[0] : raw;
  if (
    candidate &&
    typeof candidate === 'object' &&
    'value' in candidate &&
    typeof (candidate as MultipartValue<unknown>).value === 'string'
  ) {
    return (candidate as MultipartValue<string>).value;
  }
  return undefined;
}

/** `Prefer: return=minimal` (RFC 7240), possibly among others. */
const prefersMinimal = (header: string | string[] | undefined): boolean =>
  String(header ?? '')
    .split(',')
    .some((preference) => /^return\s*=\s*"?minimal"?$/i.test(preference.split(';')[0]!.trim()));

/** Whether the only differences are the ones the short answer names. Whatever else was kept is still the same object. */
const isAsSent = (saved: MindmapDocument, sent: unknown): boolean =>
  Object.entries(sent as MindmapDocument).every(
    ([key, value]) => key === 'revision' || key === 'updatedAt' || saved[key as keyof MindmapDocument] === value,
  );

/** Header for a download named after the map. The plain name is for old browsers and has no umlauts. */
function attachment(title: string, extension: string): string {
  const name = `${title.replace(/[\\/:*?"<>|\p{Cc}\p{Cs}]/gu, '-').trim() || 'Mindmap'}.${extension}`;
  const encoded = encodeURIComponent(name).replace(/['()]/g, (c) => `%${c.charCodeAt(0).toString(16)}`);
  return `attachment; filename="${slugifyTitle(title)}.${extension}"; filename*=UTF-8''${encoded}`;
}

/** Importing uses the title before the map is created, which is where it is checked otherwise. */
function assertOptionalTitle(title: unknown): void {
  if (title !== undefined && title !== null && typeof title !== 'string') {
    throw new ValidationError('title must be a string.');
  }
}

/** The connection ended too early, or this is no form at all. Not an error of the server. */
function cutOff(error: unknown): never {
  if (typeof (error as { statusCode?: unknown }).statusCode === 'number') throw error;
  throw new ValidationError('The upload is not complete.', [String(error)], 'upload_incomplete');
}

async function* untilCutOff(file: AsyncIterable<Uint8Array>): AsyncGenerator<Uint8Array> {
  try {
    yield* file;
  } catch (error) {
    cutOff(error);
  }
}

function parseOptionalPositiveNumber(value: string | number | undefined): number | undefined {
  if (typeof value === 'number') {
    return Number.isFinite(value) && value > 0 ? value : undefined;
  }
  if (typeof value === 'string' && value.trim().length > 0) {
    const parsed = Number(value);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : undefined;
  }
  return undefined;
}

export async function buildApp(options: BuildAppOptions): Promise<FastifyInstance> {
  const app = Fastify({
    logger: options.logger
      ? { ...(options.logger === true ? {} : options.logger), serializers: { req: loggedRequest } }
      : false,
    bodyLimit: MAX_BODY_BYTES,
    // Ids and names of files have up to 128 characters
    routerOptions: { maxParamLength: 200 },
  });

  const room = options.heapRoom ?? new HeapRoom();
  const storage = new FileSystemStorage(options.dataDir, room);
  await storage.init();

  const search = new LiveSearch(storage, (error) => app.log.error(error, 'Search index'));
  // The server answers right away, only a search waits for the index
  app.addHook('onListen', async () => search.buildInBackground());
  app.addHook('onClose', () => search.close());

  let isClosing = false;
  let cleaning: Promise<void> | null = null;
  app.addHook('onListen', async () => {
    cleaning = storage.removeAbandonedFiles(() => isClosing).then(
      (count) => void (count > 0 && app.log.info(`Removed ${count} temporary files of an earlier crash`)),
      (error: unknown) => app.log.error(error, 'Temporary files'),
    ).then(() => storage.separateVersions(() => isClosing)).catch((error: unknown) => app.log.error(error, 'Versions'));
  });
  app.addHook('onClose', async () => {
    isClosing = true;
    await cleaning;
  });

  // The connection may be gone before the work is done. The process must not end in the middle of it
  const changes = new Set<Promise<unknown>>();
  app.addHook('onRoute', (route) => {
    if (route.method === 'GET' || route.method === 'HEAD') return;
    const { handler } = route;
    route.handler = function (request, reply) {
      const change = Promise.resolve(handler.call(this, request, reply)).finally(() => changes.delete(change));
      changes.add(change);
      return change;
    };
  });
  app.addHook('onClose', async () => void (await Promise.allSettled(changes)));

  const paperless = new PaperlessClient(options.paperless);

  enforceAllowedHosts(app, options.allowedHosts);
  keepOutForeignPages(app);

  compressJson(app);

  await app.register(multipart, {
    limits: {
      fileSize: MAX_ASSET_BYTES,
      files: 1,
    },
  });

  // One large map can need most of the heap, and a full heap ends the process. So large maps wait for each
  // other, and a body that does not even fit alone is refused before it is read
  const leaveRoom = new WeakMap<FastifyRequest, () => void>();
  /** The map this is about gets read as well, whatever is in the body. */
  const neededForStored = async (request: FastifyRequest): Promise<number> => {
    const { id } = request.params as { id?: string };
    const route = request.routeOptions.url ?? '';
    if (!id || route.includes('/assets')) return 0;
    return route.startsWith('/api/trash/') ? storage.heapNeededForTrashed(id) : storage.heapNeededForMap(id);
  };
  const parseJson = app.getDefaultJsonParser('error', 'error');
  app.addContentTypeParser<Buffer>('application/json', { parseAs: 'buffer' }, (request, body, done) => {
    // `parseJson` takes a buffer as well
    const parse = () => void parseJson(request, body as unknown as string, done);
    if (body.length < SMALL_BODY_BYTES) return parse();
    const route = request.routeOptions.url ?? '';
    const needed = route.startsWith('/api/import/')
      ? heapNeededForImport(body)
      : heapNeededFor(body, route.includes('/assets') ? COPIES_OF_SKETCH : undefined);
    if (room.isTooMuch(needed)) return done(new TooLargeForHeapError());
    void neededForStored(request)
      .then((stored) => room.enter(Math.max(needed, needed / 2 + stored)))
      .then((leave) => {
        leaveRoom.set(request, leave);
        parse();
      });
  });
  app.addHook('preHandler', async (request) => {
    if (leaveRoom.has(request)) return;
    const needed = await neededForStored(request);
    if (needed > 0) leaveRoom.set(request, await room.enter(needed));
  });
  // Comes after the handler, also after an error and when nobody listens any more
  app.addHook('onSend', async (request, _reply, payload) => {
    const leave = leaveRoom.get(request);
    if (!leave) return payload;
    // Outside of the heap, a slow connection may need it for long
    const answer = typeof payload === 'string' ? Buffer.from(payload) : payload;
    leave();
    return answer;
  });

  // Allow raw image/svg+xml request bodies for PUT /api/maps/:id/assets/:filename
  app.addContentTypeParser(
    'image/svg+xml',
    { parseAs: 'string' },
    (_request, body, done) => {
      done(null, body);
    },
  );

  app.setErrorHandler((error, _request, reply) => {
    if (error instanceof ConflictError) {
      return reply.code(409).send({
        error: 'conflict',
        serverMap: error.serverMap,
        serverRevision: error.serverRevision,
        expectedRevision: error.expectedRevision,
      });
    }

    if (error instanceof InvalidIdError) {
      return reply.code(400).send({
        error: error.code,
        message: error.message,
      });
    }

    if (error instanceof ValidationError) {
      return reply.code(400).send({
        error: error.code,
        message: error.message,
        details: error.details,
      });
    }

    if (error instanceof TooDeepError) {
      return reply.code(400).send({ error: error.code, message: error.message });
    }

    if (error instanceof NotFoundError) {
      return reply.code(404).send({
        error: error.code,
        message: error.message,
      });
    }

    if (error instanceof AlreadyExistsError) {
      return reply.code(409).send({
        error: error.code,
        message: error.message,
      });
    }

    if ((error as { code?: unknown }).code === 'FST_REQ_FILE_TOO_LARGE') {
      return reply.code(413).send({ error: 'file_too_large', message: ASSET_TOO_LARGE_MESSAGE });
    }

    if ((error as { code?: unknown }).code === 'FST_ERR_CTP_BODY_TOO_LARGE') {
      return reply.code(413).send({ error: 'body_too_large', message: BODY_TOO_LARGE_MESSAGE });
    }

    if (error instanceof TooLargeForHeapError) {
      return reply.code(413).send({ error: error.code, message: error.message });
    }

    const statusCode =
      typeof (error as { statusCode?: unknown }).statusCode === 'number'
        ? (error as { statusCode: number }).statusCode
        : 500;

    if (statusCode < 500) {
      return reply.code(statusCode).send({
        error: 'bad_request',
        message: error instanceof Error ? error.message : 'Bad request',
      });
    }

    app.log.error(error);
    return reply.code(500).send({
      error: 'internal_error',
      message: 'Internal server error',
    });
  });

  // Health
  // Docker asks twice a minute
  app.get('/api/health', { logLevel: 'warn' }, async () => {
    return {
      status: 'ok',
      formatVersion: FORMAT_VERSION,
    };
  });

  // Maps CRUD
  app.get('/api/maps', async () => {
    await search.firstBuild();
    const maps = await storage.listMaps();
    return { maps };
  });

  app.post<{ Body?: { id?: string; title?: string; map?: unknown } }>(
    '/api/maps',
    async (request, reply) => {
      // Nothing at all is fine and makes an empty map, but `null` or a number is a mistake
      const body = request.body === undefined ? {} : request.body;
      if (body === null || typeof body !== 'object' || Array.isArray(body)) {
        throw new ValidationError('Request body must contain { id?, title?, map? }.');
      }
      const map = await storage.createMap({
        id: body.id,
        title: body.title,
        map: body.map,
      });
      search.markChanged(map.id);
      return reply.code(201).send({ map });
    },
  );

  app.get<{ Params: { id: string } }>('/api/maps/:id', async (request, reply) => {
    const header = request.headers['if-none-match'];
    let etag: string | null = null;
    const loaded = await storage.loadMapUnless(request.params.id, (key) => {
      etag = etagOf(MAP_ANSWER, key);
      return isKnown(etag, header);
    });
    if (loaded) etag = loaded.key && etagOf(MAP_ANSWER, loaded.key);
    if (etag) reply.header('ETag', etag);
    // Browsers may keep it, but have to ask before they use it
    reply.header('Cache-Control', 'private, no-cache');
    varyByEncoding(reply);
    return loaded ? { map: loaded.doc } : reply.code(304).send();
  });

  app.put<{
    Params: { id: string };
    Body?: { map?: unknown; expectedRevision?: number; expectedCreatedAt?: string };
  }>('/api/maps/:id', async (request, reply) => {
    const body = request.body;
    if (!body || typeof body !== 'object' || body.map === undefined) {
      throw new ValidationError('Request body must contain { map, expectedRevision? }.');
    }

    const map = await storage.saveMap(
      request.params.id,
      body.map,
      body.expectedRevision,
      body.expectedCreatedAt,
    );
    search.markChanged(map.id);
    // Half characters are replaced, and then the app has to know
    if (prefersMinimal(request.headers.prefer) && isAsSent(map, body.map)) {
      const { id, revision, updatedAt, nodes } = map;
      reply.header('Preference-Applied', 'return=minimal');
      return { saved: { id, revision, updatedAt, nodeCount: Object.keys(nodes).length } };
    }
    return { map };
  });

  app.put<{ Params: { id: string }; Body?: { pinned?: unknown } }>(
    '/api/maps/:id/pin',
    async (request) => {
      const pinned = request.body?.pinned;
      if (typeof pinned !== 'boolean') {
        throw new ValidationError('Request body must contain { pinned: boolean }.');
      }
      await storage.setPinned(request.params.id, pinned);
      return { id: request.params.id, pinned };
    },
  );

  app.delete<{ Params: { id: string } }>('/api/maps/:id', async (request) => {
    const trashed = await storage.moveToTrash(request.params.id);
    search.markChanged(request.params.id);
    return { trashed };
  });

  // Trash
  app.get('/api/trash', async () => {
    const items = await storage.listTrash();
    return { items };
  });

  app.get<{ Params: { id: string } }>('/api/trash/:id', async (request) => ({
    map: await storage.getTrashedMap(request.params.id),
  }));

  app.post<{ Params: { id: string } }>(
    '/api/trash/:id/restore',
    async (request) => {
      const result = await storage.restoreFromTrash(request.params.id);
      search.markChanged(result.map.id);
      return result;
    },
  );

  app.delete<{ Params: { id: string } }>('/api/trash/:id', async (request) => {
    await storage.deleteFromTrash(request.params.id);
    return { deleted: request.params.id };
  });

  // History
  app.get<{ Params: { id: string } }>(
    '/api/maps/:id/history',
    async (request) => {
      const versions = await storage.listHistory(request.params.id);
      return { versions };
    },
  );

  app.get<{ Params: { id: string; versionId: string } }>(
    '/api/maps/:id/history/:versionId',
    async (request) => {
      const map = await storage.getHistoryVersion(
        request.params.id,
        request.params.versionId,
      );
      return { map };
    },
  );

  app.post<{ Params: { id: string; versionId: string } }>(
    '/api/maps/:id/history/:versionId/restore',
    async (request) => {
      const map = await storage.restoreHistoryVersion(
        request.params.id,
        request.params.versionId,
      );
      search.markChanged(map.id);
      return { map };
    },
  );

  // Etappe 3: Assets (Images & SVG Sketches)
  app.post<{
    Params: { id: string };
    Body?: {
      type?: 'image' | 'sketch';
      svg?: string;
      width?: number;
      height?: number;
      alt?: string;
      filename?: string;
    };
  }>('/api/maps/:id/assets', async (request, reply) => {
    if (request.isMultipart()) {
      // More than one file is no error, but only the first one counts
      const parts = request.parts({ limits: { files: Infinity } });
      const next = async () => (await parts.next().catch(cutOff)).value as Multipart | undefined;
      let part = await next();
      while (part && part.type !== 'file') part = await next();
      if (!part) {
        throw new ValidationError('No file provided in multipart upload.');
      }

      const { file, fields, mimetype, filename } = part;
      const result = await storage.receiveAsset(request.params.id, mimetype, untilCutOff(file), async () => {
        // It was cut off there
        if (file.truncated) throw new app.multipartErrors.RequestFileTooLargeError();
        for (let rest = await next(); rest; rest = await next()) {
          if (rest.type === 'file') rest.file.resume();
        }
        return {
          filename: readMultipartField(fields, 'filename') ?? filename,
          mimeType: mimetype,
          type: readMultipartField(fields, 'type') === 'sketch' ? 'sketch' : 'image',
          width: parseOptionalPositiveNumber(readMultipartField(fields, 'width')),
          height: parseOptionalPositiveNumber(readMultipartField(fields, 'height')),
          alt: readMultipartField(fields, 'alt'),
        };
      });

      return reply.code(201).send(result);
    }

    const body = request.body;
    if (!body || typeof body !== 'object' || typeof body.svg !== 'string') {
      throw new ValidationError(
        'Expected multipart/form-data file upload or JSON { type: "sketch", svg: "<svg..." }.',
      );
    }

    const result = await storage.saveAsset(request.params.id, {
      filename: body.filename,
      mimeType: 'image/svg+xml',
      buffer: Buffer.from(body.svg, 'utf8'),
      type: body.type === 'image' ? 'image' : 'sketch',
      width: parseOptionalPositiveNumber(body.width),
      height: parseOptionalPositiveNumber(body.height),
      alt: body.alt,
    });

    return reply.code(201).send(result);
  });

  app.put<{
    Params: { id: string; filename: string };
    Body?: string | { svg?: string };
  }>('/api/maps/:id/assets/:filename', async (request) => {
    let svgText: string | undefined;
    if (typeof request.body === 'string') {
      svgText = request.body;
    } else if (
      request.body &&
      typeof request.body === 'object' &&
      typeof request.body.svg === 'string'
    ) {
      svgText = request.body.svg;
    }

    if (typeof svgText !== 'string') {
      throw new ValidationError(
        'Expected JSON { svg: "<svg..." } or raw image/svg+xml body.',
      );
    }

    const updated = await storage.updateAsset(
      request.params.id,
      request.params.filename,
      Buffer.from(svgText, 'utf8'),
    );
    return updated;
  });

  app.get<{ Params: { id: string; filename: string } }>(
    '/api/maps/:id/assets/:filename',
    async (request, reply) => {
      const { stream, size, mimeType, key } = await storage.openAsset(
        request.params.id,
        request.params.filename,
      );
      const cacheControl =
        mimeType === 'image/svg+xml' ? 'no-cache' : 'private, max-age=60';
      const etag = key && etagOf('asset1', key);
      // An SVG opened on its own is a page of this server, and its scripts could do everything
      reply.header('Content-Security-Policy', ASSET_POLICY);
      if (etag) reply.header('ETag', etag);
      if (etag && isKnown(etag, request.headers['if-none-match'])) {
        stream.destroy();
        return reply.code(304).header('Cache-Control', cacheControl).send();
      }
      return reply
        .header('Content-Type', mimeType)
        .header('Content-Length', size)
        .header('Cache-Control', cacheControl)
        .header('X-Content-Type-Options', 'nosniff')
        .send(stream);
    },
  );

  app.delete<{ Params: { id: string; filename: string } }>(
    '/api/maps/:id/assets/:filename',
    async (request) => {
      const removed = await storage.deleteAsset(request.params.id, request.params.filename);
      return { deleted: request.params.filename, kept: !removed };
    },
  );

  // Etappe 4: Paperless-ngx Read-Only Proxy
  app.get('/api/paperless/status', async () => {
    return paperless.getStatus();
  });

  app.get<{ Querystring: { q?: string } }>(
    '/api/paperless/search',
    async (request) => {
      const q = typeof request.query?.q === 'string' ? request.query.q : '';
      return paperless.search(q);
    },
  );

  // Etappe 5: Global In-Memory Search Index
  app.get<{ Querystring: { q?: string; limit?: string } }>(
    '/api/search',
    async (request) => {
      const query = typeof request.query?.q === 'string' ? request.query.q : '';
      const rawLimit = Number(request.query?.limit ?? '50');
      const limit = Number.isFinite(rawLimit)
        ? Math.max(1, Math.min(200, Math.round(rawLimit)))
        : 50;
      const results = await search.search(query, limit);
      return { query, results };
    },
  );

  app.post('/api/search/rebuild', async () => {
    return search.rebuild();
  });

  // Etappe 5: ZIP Backup Export
  app.get('/api/export/zip', async (_request, reply) => {
    await storage.init();
    return reply
      .header('Content-Type', 'application/zip')
      .header('Content-Disposition', 'attachment; filename="mindmaps-backup.zip"')
      .header('Cache-Control', 'no-store')
      .send(zipStream(storage.backupEntries()));
  });

  // Etappe 5: Markdown & Freeplane Import / Export
  app.post<{ Body?: { markdown?: string; title?: string; id?: string } }>(
    '/api/import/markdown',
    async (request, reply) => {
      const body = request.body;
      if (!body || typeof body !== 'object' || typeof body.markdown !== 'string') {
        throw new ValidationError('Request body must contain { markdown: string, title? }.');
      }
      assertOptionalTitle(body.title);

      const parsed = parseMarkdownToMindmap(body.markdown, {
        title: body.title,
      });

      const map = await storage.createMap({
        id: body.id,
        title: body.title ?? parsed.title,
        map: parsed,
      });
      search.markChanged(map.id);
      return reply.code(201).send({ map });
    },
  );

  app.post<{ Body?: { xml?: string; title?: string; id?: string } }>(
    '/api/import/freeplane',
    async (request, reply) => {
      const body = request.body;
      if (!body || typeof body !== 'object' || typeof body.xml !== 'string') {
        throw new ValidationError('Request body must contain { xml: string, title? }.');
      }
      assertOptionalTitle(body.title);

      let parsed;
      try {
        parsed = importFromFreeplaneXml(body.xml, {
          title: body.title,
        });
      } catch (err) {
        if (err instanceof TooDeepError) throw err;
        const reason = err instanceof Error ? err.message : String(err);
        throw new ValidationError('Die Datei ist beschädigt oder keine Freeplane-Karte.', [reason], 'not_freeplane');
      }

      const map = await storage.createMap({
        id: body.id,
        title: body.title ?? parsed.title,
        map: parsed,
      });
      search.markChanged(map.id);
      return reply.code(201).send({ map });
    },
  );

  app.get<{ Params: { id: string } }>(
    '/api/maps/:id/export/markdown',
    async (request, reply) => {
      const map = await storage.getMap(request.params.id);
      const md = generateMarkdown(map);
      return reply
        .header('Content-Type', 'text/markdown; charset=utf-8')
        .header('Content-Disposition', attachment(map.title, 'md'))
        .send(md);
    },
  );

  app.get<{ Params: { id: string } }>(
    '/api/maps/:id/export/freeplane',
    async (request, reply) => {
      const map = await storage.getMap(request.params.id);
      const xml = exportToFreeplaneXml(map);
      return reply
        .header('Content-Type', 'application/xml; charset=utf-8')
        .header('Content-Disposition', attachment(map.title, 'mm'))
        .send(xml);
    },
  );

  // Optional static SPA hosting
  const staticDir = options.staticDir ? path.resolve(options.staticDir) : undefined;
  const hasStaticDir = Boolean(staticDir && fs.existsSync(staticDir));

  if (hasStaticDir && staticDir) {
    app.addHook('onSend', async (request, reply) => {
      if (!request.url.startsWith('/api/')) varyByEncoding(reply);
    });
    await app.register(fastifyStatic, {
      root: staticDir,
      prefix: '/',
      wildcard: false,
      cacheControl: false,
      // The build puts `.br` and `.gz` next to the files. Where they are missing, the file itself is sent
      preCompressed: true,
      setHeaders: (reply, filePath) => {
        // Names under assets/ contain a hash of the content. Everything else is checked every time, so
        // that no old index.html or service worker keeps an old version alive
        const isHashed = filePath.startsWith(path.join(staticDir, 'assets') + path.sep);
        reply.header(
          'Cache-Control',
          isHashed ? 'public, max-age=31536000, immutable' : 'no-cache',
        );
      },
    });

    app.setNotFoundHandler((request, reply) => {
      if (request.url.startsWith('/api/') || request.url === '/api') {
        return reply.code(404).send({ error: 'not_found', message: 'Route not found.' });
      }
      // A missing file must not look like the page, e.g. a script of an old version
      const isPage = !request.url.startsWith('/assets/');
      if (request.method === 'GET' && isPage && fs.existsSync(path.join(staticDir, 'index.html'))) {
        return reply.sendFile('index.html');
      }
      return reply.code(404).send({ error: 'not_found', message: 'Not found.' });
    });
  } else {
    app.setNotFoundHandler((_request, reply) => {
      return reply.code(404).send({ error: 'not_found', message: 'Route not found.' });
    });
  }

  return app;
}
