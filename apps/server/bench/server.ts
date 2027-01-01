import { execFileSync, spawn, type ChildProcess } from 'node:child_process';
import * as fs from 'node:fs';
import * as net from 'node:net';
import * as path from 'node:path';
import { request } from './http.js';

/** A checkout with everything built: apps/server/dist, packages/core/dist, apps/web/dist, node_modules. */
export interface Build {
  label: string;
  root: string;
}

export function openBuild(root: string): Build {
  const resolved = path.resolve(root);
  for (const needed of ['apps/server/dist/index.js', 'packages/core/dist/index.js', 'apps/web/dist/index.html']) {
    if (!fs.existsSync(path.join(resolved, needed))) throw new Error(`${resolved}: ${needed} fehlt, bitte erst bauen.`);
  }
  // Otherwise "old" would silently run with the core of another checkout
  const core = fs.realpathSync(path.join(resolved, 'node_modules/@mindmap/core'));
  if (core !== fs.realpathSync(path.join(resolved, 'packages/core'))) {
    throw new Error(`${resolved}: node_modules/@mindmap/core gehört zu einem anderen Ordner.`);
  }
  return { label: path.basename(resolved), root: resolved };
}

export function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const probe = net.createServer();
    probe.once('error', reject);
    probe.listen(0, '127.0.0.1', () => {
      const { port } = probe.address() as net.AddressInfo;
      probe.close(() => resolve(port));
    });
  });
}

export interface StartOptions {
  /** Put before the node command, e.g. strace. */
  wrapper?: string[];
  nodeArgs?: string[];
  node?: string;
}

export class Server {
  private constructor(
    private readonly child: ChildProcess,
    /** Of node itself, not of a wrapper. */
    readonly pid: number,
    readonly port: number,
    /** From starting the process until the first answer. */
    readonly startMs: number,
    readonly startCpuMs: number,
    readonly startRssMb: number,
    readonly startPeakMb: number,
    readonly startGhz: number | undefined,
  ) {}

  static async start(build: Build, dataDir: string, options: StartOptions = {}): Promise<Server> {
    const port = await freePort();
    const command = [
      ...(options.wrapper ?? []),
      options.node ?? process.execPath,
      ...(options.nodeArgs ?? []),
      path.join(build.root, 'apps/server/dist/index.js'),
    ];
    const clock = new ClockRate();
    const begin = performance.now();
    // Nothing of the caller's environment gets in, no Paperless address and no token
    const child = spawn(command[0]!, command.slice(1), {
      cwd: dataDir,
      env: {
        PATH: process.env.PATH,
        NODE_ENV: 'production',
        HOST: '127.0.0.1',
        PORT: String(port),
        DATA_DIR: dataDir,
        STATIC_DIR: path.join(build.root, 'apps/web/dist'),
        PAPERLESS_URL: 'http://127.0.0.1:9',
      },
      stdio: ['ignore', 'ignore', 'pipe'],
    });
    let errors = '';
    child.stderr!.on('data', (chunk: Buffer) => (errors = (errors + chunk.toString()).slice(-4000)));
    for (;;) {
      if (child.exitCode !== null) {
        clock.stop();
        throw new Error(`Server beendet sich beim Start (${child.exitCode}): ${errors}`);
      }
      try {
        const answer = await request(port, 'GET', '/api/health');
        if (answer.status === 200) break;
      } catch {
        await new Promise((resolve) => setTimeout(resolve, 3));
      }
    }
    const startMs = performance.now() - begin;
    const ghz = clock.stop();
    const pid = options.wrapper
      ? Number(fs.readFileSync(`/proc/${child.pid}/task/${child.pid}/children`, 'utf8').trim().split(' ')[0])
      : child.pid!;
    const memory = readMemory(pid);
    return new Server(child, pid, port, startMs, readCpuMs(pid), memory.rss, memory.peak, ghz);
  }

  cpuMs(): number {
    return readCpuMs(this.pid);
  }

  memory(): { rss: number; peak: number } {
    return readMemory(this.pid);
  }

  /** From now on `peak` only counts what comes next. */
  resetPeak(): void {
    fs.writeFileSync(`/proc/${this.pid}/clear_refs`, '5');
  }

  /** Bytes the process has handed to the kernel, and bytes meant for the disk. */
  written(): { all: number; disk: number } {
    const io = fs.readFileSync(`/proc/${this.pid}/io`, 'utf8');
    return { all: Number(/wchar: (\d+)/.exec(io)![1]), disk: Number(/\nwrite_bytes: (\d+)/.exec(io)![1]) };
  }

  async stop(): Promise<void> {
    if (this.child.exitCode !== null) return;
    const gone = new Promise((resolve) => this.child.once('exit', resolve));
    process.kill(this.pid, 'SIGTERM');
    const timer = setTimeout(() => process.kill(this.pid, 'SIGKILL'), 20_000);
    await gone;
    clearTimeout(timer);
  }
}

/** All threads, also those for files and garbage collection. */
function readCpuMs(pid: number): number {
  let total = 0;
  for (const thread of fs.readdirSync(`/proc/${pid}/task`)) {
    total += Number(fs.readFileSync(`/proc/${pid}/task/${thread}/schedstat`, 'utf8').split(' ')[0]);
  }
  return total / 1e6;
}

function readMemory(pid: number): { rss: number; peak: number } {
  const status = fs.readFileSync(`/proc/${pid}/status`, 'utf8');
  const mb = (key: string) => Math.round(Number(new RegExp(`${key}:\\s+(\\d+)`).exec(status)![1]) / 102.4) / 10;
  return { rss: mb('VmRSS'), peak: mb('VmHWM') };
}

/**
 * Mean clock rate of the cores that are used. A laptop that gets hot drops to half of it, and then
 * everything takes twice as long although nothing has changed.
 */
export class ClockRate {
  private readonly samples: number[] = [];
  private readonly timer: NodeJS.Timeout;
  private readonly files = (process.env.BENCH_CORES ?? '0')
    .split(',')
    .map((core) => `/sys/devices/system/cpu/cpu${core}/cpufreq/scaling_cur_freq`)
    .filter((file) => fs.existsSync(file));

  constructor() {
    this.timer = setInterval(() => this.sample(), 50);
    this.sample();
  }

  private sample(): void {
    // The busy one of the two counts
    if (this.files.length > 0) this.samples.push(Math.max(...this.files.map((file) => Number(fs.readFileSync(file, 'utf8')))));
  }

  /** Undefined on computers that do not tell. */
  stop(): number | undefined {
    clearInterval(this.timer);
    this.sample();
    if (this.samples.length === 0) return undefined;
    return Math.round(this.samples.reduce((sum, khz) => sum + khz, 0) / this.samples.length / 1e4) / 100;
  }
}

/** File system a folder is on. On tmpfs fsync costs nothing, so measuring there would be wrong. */
export function fileSystem(dir: string): string {
  const type = execFileSync('findmnt', ['-n', '-o', 'FSTYPE', '-T', dir], { encoding: 'utf8' }).trim();
  if (type === 'tmpfs' || type === 'ramfs') {
    throw new Error(`${dir} liegt auf ${type}. Dort kostet fsync nichts, bitte --work auf eine echte Platte legen.`);
  }
  return type;
}

/** Copies a collection and waits until it is on disk, so that the first fsync does not pay for the copy. */
export function copyStock(from: string, to: string): void {
  fs.rmSync(to, { recursive: true, force: true });
  execFileSync('cp', ['-r', '--preserve=timestamps', from, to]);
  settle(to);
}

export function settle(dir: string): void {
  execFileSync('sync', ['-f', dir]);
}
