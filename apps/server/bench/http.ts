import * as http from 'node:http';
import { Worker } from 'node:worker_threads';

const agent = new http.Agent({ keepAlive: true, maxSockets: 64 });

export interface Answer {
  status: number;
  headers: http.IncomingHttpHeaders;
  /** Until the last byte has arrived. */
  ms: number;
  /** As sent, before unpacking. */
  bytes: number;
  /** Everything with `keep`, otherwise only the last bytes. */
  body: Buffer;
}

export interface RequestOptions {
  body?: Buffer | string;
  headers?: http.OutgoingHttpHeaders;
  keep?: boolean;
}

export function request(port: number, method: string, path: string, options: RequestOptions = {}): Promise<Answer> {
  return new Promise((resolve, reject) => {
    const begin = performance.now();
    const headers: http.OutgoingHttpHeaders = { ...options.headers };
    if (options.body !== undefined) {
      headers['content-length'] = Buffer.byteLength(options.body);
      headers['content-type'] ??= 'application/json';
    }
    const req = http.request({ host: '127.0.0.1', port, method, path, headers, agent }, (res) => {
      const chunks: Buffer[] = [];
      let bytes = 0;
      res.on('data', (chunk: Buffer) => {
        bytes += chunk.length;
        if (!options.keep) chunks.length = Math.min(chunks.length, 1);
        if (!options.keep && chunks.length > 0) chunks[0] = Buffer.concat([chunks[0]!, chunk]).subarray(-64);
        else chunks.push(options.keep ? chunk : Buffer.from(chunk.subarray(-64)));
      });
      res.on('error', reject);
      res.on('end', () =>
        resolve({
          status: res.statusCode ?? 0,
          headers: res.headers,
          ms: performance.now() - begin,
          bytes,
          body: Buffer.concat(chunks),
        }),
      );
    });
    req.on('error', reject);
    req.end(options.body);
  });
}

export async function json<T>(port: number, method: string, path: string, body?: unknown): Promise<T> {
  const options = body === undefined ? { keep: true } : { keep: true, body: JSON.stringify(body) };
  const answer = await request(port, method, path, options);
  if (answer.status >= 300) throw new Error(`${method} ${path}: ${answer.status} ${answer.body.toString().slice(0, 300)}`);
  return JSON.parse(answer.body.toString()) as T;
}

/**
 * Asks for /api/health over and over from a thread of its own, so that a busy load generator does not
 * look like a busy server.
 */
export class Probe {
  private constructor(private readonly worker: Worker) {}

  static async start(port: number): Promise<Probe> {
    const code = `
      const http = require('node:http');
      const { parentPort, workerData } = require('node:worker_threads');
      const agent = new http.Agent({ keepAlive: true });
      const times = [];
      let running = true;
      parentPort.once('message', () => { running = false; });
      const ask = () => {
        const begin = performance.now();
        http.get({ host: '127.0.0.1', port: workerData, path: '/api/health', agent }, (res) => {
          res.resume();
          res.on('end', () => {
            times.push(performance.now() - begin);
            if (times.length === 1) parentPort.postMessage('ready');
            if (running) setTimeout(ask, 10);
            else { parentPort.postMessage(times); agent.destroy(); }
          });
        }).on('error', (error) => { throw error; });
      };
      ask();`;
    const worker = new Worker(code, { eval: true, workerData: port });
    await new Promise((resolve, reject) => {
      worker.once('message', resolve);
      worker.once('error', reject);
    });
    return new Probe(worker);
  }

  stop(): Promise<number[]> {
    return new Promise((resolve, reject) => {
      this.worker.once('message', resolve);
      this.worker.once('error', reject);
      this.worker.postMessage('stop');
    });
  }
}
