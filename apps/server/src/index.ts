import * as path from 'node:path';
import { buildApp } from './app.js';

const PORT = Number(process.env.PORT ?? '8109');
const HOST = process.env.HOST ?? '0.0.0.0';
const DATA_DIR = path.resolve(process.env.DATA_DIR ?? './daten');
const STATIC_DIR = process.env.STATIC_DIR
  ? path.resolve(process.env.STATIC_DIR)
  : undefined;
const PAPERLESS_URL = process.env.PAPERLESS_URL;
const PAPERLESS_TOKEN = process.env.PAPERLESS_TOKEN;

async function main(): Promise<void> {
  const app = await buildApp({
    dataDir: DATA_DIR,
    staticDir: STATIC_DIR,
    logger: true,
    paperless: {
      baseUrl: PAPERLESS_URL,
      token: PAPERLESS_TOKEN,
    },
  });

  const shutdown = async (): Promise<void> => {
    await app.close();
    process.exit(0);
  };

  process.on('SIGINT', () => {
    void shutdown();
  });
  process.on('SIGTERM', () => {
    void shutdown();
  });

  await app.listen({ port: PORT, host: HOST });
}

main().catch((err) => {
  console.error('Failed to start Mindmap server:', err);
  process.exit(1);
});
