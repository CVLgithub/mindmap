import * as fs from 'node:fs';
import * as path from 'node:path';
import cors from '@fastify/cors';
import fastifyStatic from '@fastify/static';
import Fastify, { type FastifyInstance } from 'fastify';
import { FORMAT_VERSION } from '@mindmap/core';
import {
  AlreadyExistsError,
  ConflictError,
  InvalidIdError,
  NotFoundError,
  ValidationError,
} from './errors.js';
import { FileSystemStorage } from './storage.js';

export interface BuildAppOptions {
  dataDir: string;
  staticDir?: string;
  logger?: boolean;
}

export async function buildApp(options: BuildAppOptions): Promise<FastifyInstance> {
  const app = Fastify({
    logger: options.logger ?? false,
    bodyLimit: 10 * 1024 * 1024, // 10 MiB for large mindmaps
  });

  const storage = new FileSystemStorage(options.dataDir);
  await storage.init();

  await app.register(cors, {
    origin: true,
    methods: ['GET', 'POST', 'PUT', 'DELETE', 'OPTIONS'],
  });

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
  app.get('/api/health', async () => {
    return {
      status: 'ok',
      formatVersion: FORMAT_VERSION,
    };
  });

  // Maps CRUD
  app.get('/api/maps', async () => {
    const maps = await storage.listMaps();
    return { maps };
  });

  app.post<{ Body?: { id?: string; title?: string; map?: unknown } }>(
    '/api/maps',
    async (request, reply) => {
      const body = request.body ?? {};
      const map = await storage.createMap({
        id: body.id,
        title: body.title,
        map: body.map,
      });
      return reply.code(201).send({ map });
    },
  );

  app.get<{ Params: { id: string } }>('/api/maps/:id', async (request) => {
    const map = await storage.getMap(request.params.id);
    return { map };
  });

  app.put<{
    Params: { id: string };
    Body?: { map?: unknown; expectedRevision?: number };
  }>('/api/maps/:id', async (request) => {
    const body = request.body;
    if (!body || typeof body !== 'object' || body.map === undefined) {
      throw new ValidationError('Request body must contain { map, expectedRevision? }.');
    }

    const map = await storage.saveMap(
      request.params.id,
      body.map,
      body.expectedRevision,
    );
    return { map };
  });

  app.delete<{ Params: { id: string } }>('/api/maps/:id', async (request) => {
    const trashed = await storage.moveToTrash(request.params.id);
    return { trashed };
  });

  // Trash
  app.get('/api/trash', async () => {
    const items = await storage.listTrash();
    return { items };
  });

  app.post<{ Params: { id: string } }>(
    '/api/trash/:id/restore',
    async (request) => {
      const result = await storage.restoreFromTrash(request.params.id);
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

  app.post<{ Params: { id: string; versionId: string } }>(
    '/api/maps/:id/history/:versionId/restore',
    async (request) => {
      const map = await storage.restoreHistoryVersion(
        request.params.id,
        request.params.versionId,
      );
      return { map };
    },
  );

  // Optional static SPA hosting
  const staticDir = options.staticDir ? path.resolve(options.staticDir) : undefined;
  const hasStaticDir = Boolean(staticDir && fs.existsSync(staticDir));

  if (hasStaticDir && staticDir) {
    await app.register(fastifyStatic, {
      root: staticDir,
      prefix: '/',
      wildcard: false,
    });

    app.setNotFoundHandler((request, reply) => {
      if (request.url.startsWith('/api/') || request.url === '/api') {
        return reply.code(404).send({ error: 'not_found', message: 'Route not found.' });
      }
      if (request.method === 'GET' && fs.existsSync(path.join(staticDir, 'index.html'))) {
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
