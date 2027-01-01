import type { Socket } from 'node:net';
import type { FastifyInstance } from 'fastify';

/** Docker kills the process 10 s after it asked. */
const MAX_WAIT_MS = 8000;

/**
 * Call before listening. The result answers everything that is running, then closes. `app.close()` alone only
 * closes connections that are idle in this very moment. One that is busy now is kept alive afterwards, for
 * over a minute. And for Node a connection is idle as soon as the whole answer is written, even if most of it
 * is still waiting to be sent.
 */
export function prepareClosing(app: FastifyInstance): (maxWaitMs?: number) => Promise<void> {
  const { server } = app;
  const idle = new Set<Socket>();
  let isClosing = false;

  server.on('connection', (socket: Socket) => {
    idle.add(socket);
    socket.once('close', () => idle.delete(socket));
  });
  server.on('request', ({ socket }, response) => {
    idle.delete(socket);
    // Everything is sent, or nobody is there any more
    response.once('close', () => {
      if (isClosing) socket.destroy();
      else if (!socket.destroyed) idle.add(socket);
    });
  });
  // server.close() calls this
  server.closeIdleConnections = () => idle.forEach((socket) => socket.destroy());

  return async (maxWaitMs = MAX_WAIT_MS) => {
    isClosing = true;
    // Somebody may take minutes to download something
    const limit = setTimeout(() => server.closeAllConnections(), maxWaitMs);
    try {
      await app.close();
    } finally {
      clearTimeout(limit);
    }
  };
}

/** A second signal changes nothing, closing ends by itself. */
export function closeOnSignal(app: FastifyInstance): void {
  const close = prepareClosing(app);
  let isClosing = false;
  const onSignal = async (): Promise<void> => {
    if (isClosing) return;
    isClosing = true;
    try {
      await close();
      process.exit(0);
    } catch (error) {
      app.log.error(error, 'Closing');
      process.exit(1);
    }
  };
  process.on('SIGINT', () => void onSignal());
  process.on('SIGTERM', () => void onSignal());
}
