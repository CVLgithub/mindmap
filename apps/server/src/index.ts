import * as path from 'node:path';
import { buildApp } from './app.js';
import { closeOnSignal } from './shutdown.js';

const PORT = Number(process.env.PORT ?? '8109');
const HOST = process.env.HOST ?? '0.0.0.0';
const DATA_DIR = path.resolve(process.env.DATA_DIR ?? './daten');
const STATIC_DIR = process.env.STATIC_DIR
  ? path.resolve(process.env.STATIC_DIR)
  : undefined;
const PAPERLESS_URL = process.env.PAPERLESS_URL;
const PAPERLESS_TOKEN = process.env.PAPERLESS_TOKEN;
const MINDMAP_ALLOWED_HOSTS = process.env.MINDMAP_ALLOWED_HOSTS;

async function main(): Promise<void> {
  const app = await buildApp({
    dataDir: DATA_DIR,
    staticDir: STATIC_DIR,
    logger: true,
    allowedHosts: MINDMAP_ALLOWED_HOSTS,
    paperless: {
      baseUrl: PAPERLESS_URL,
      token: PAPERLESS_TOKEN,
    },
  });

  closeOnSignal(app);
  await app.listen({ port: PORT, host: HOST });
}

/** Docker creates a missing folder as root, and then this is the first thing that fails. */
function isForbidden(err: unknown): err is NodeJS.ErrnoException {
  const { code, path: file } = err as NodeJS.ErrnoException;
  return ['EACCES', 'EPERM', 'EROFS'].includes(code ?? '') && Boolean(file?.startsWith(DATA_DIR));
}

main().catch((err: unknown) => {
  if (isForbidden(err)) {
    const user = process.getuid?.() ?? 1000;
    console.error(
      `Der Datenordner ${DATA_DIR} ist für den Server nicht beschreibbar (${err.code}). Er muss der Benutzer-ID ${user} gehören.\n` +
        `Auf dem Rechner, auf dem Docker läuft, im Ordner der docker-compose.yml: sudo chown -R ${user}:${user} daten\n` +
        '(statt daten den Ordner aus DATA_DIR_HOST, falls er in der .env steht)',
    );
  } else {
    console.error('Failed to start Mindmap server:', err);
  }
  process.exit(1);
});
