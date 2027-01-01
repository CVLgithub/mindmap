import { execFileSync, spawnSync } from 'node:child_process';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { parseArgs } from 'node:util';
import { LARGEST_IMAGE, MAP_100, MAP_1000, MAP_5000, addMoreImages, describeStock, writeStock, type StockInfo, type StockName } from './data.js';
import { json, request } from './http.js';
import { topFunctions, type Profile } from './profile.js';
import { comparisonTable, failed, table, type Meta, type Report } from './report.js';
import { GROUP_NAMES, Typist, imageForm, runAll, type RunOptions } from './scenarios.js';
import { Server, copyStock, fileSystem, freePort, openBuild, settle, type Build } from './server.js';
import { MIN_ROUNDS, compare, median, type Comparison, type Result } from './stats.js';
import { measureTyping } from './typing.js';
import type { MindmapDocument } from '@mindmap/core';

const USAGE = `Aufruf: npm run bench -w @mindmap/server -- <Befehl> [Optionen]
  run <Build>              alles einmal messen
  compare <alt> <neu>      abwechselnd messen (A B, B A …) und vergleichen
  io <Build>               fsync und geschriebene Bytes je Speichern (strace)
  profile <Build>          CPU-Profile: die teuersten Funktionen
  typing <Build>           wie oft die Web-App beim Tippen speichert
  container <Image>        großer Bestand und 200 MB Bilder mit 256 MB RAM in Docker
  table <json> [<json>]    Ergebnisse von run als Markdown-Tabelle
<Build> ist ein Checkout, in dem npm run build gelaufen ist.
  --work <Ordner>   für Testdaten, nicht auf tmpfs (Standard ~/.cache/mindmap-bench/work)
  --out <Datei>     Ergebnis als JSON
  --only <Gruppen>  mit Kommas getrennt: ${GROUP_NAMES.join(', ')}
  --budget <ms>     Messzeit je Szenario (run 2000, compare 800). Ein voller Lauf dauert rund 5 Minuten,
                    ein voller Vergleich rund 30: für compare am besten --only benutzen
  --rounds <n>      Runden von compare (Standard ${MIN_ROUNDS})
  --heap <Werte>    für container: Grenzen in MB, „ohne“ oder „image“, mit Kommas getrennt (Standard image)
  --node <Datei>    Node für den Server, im Betrieb läuft Version 22`;

const { positionals, values } = parseArgs({
  allowPositionals: true,
  options: {
    work: { type: 'string', default: path.join(os.homedir(), '.cache/mindmap-bench/work') },
    out: { type: 'string' },
    only: { type: 'string', default: '' },
    budget: { type: 'string' },
    rounds: { type: 'string', default: String(MIN_ROUNDS) },
    heap: { type: 'string', default: 'image' },
    node: { type: 'string', default: process.execPath },
  },
});
const [command, ...args] = positionals;
// npm starts this in apps/server, paths are meant from where the user is
const from = (file: string) => path.resolve(process.env.INIT_CWD ?? '.', file);
const work = from(values.work);
const log = (line: string) => console.error(line);

/** Starts this script again on two cores of its own choice, with low priority. Servers inherit both. */
function pin(): void {
  if (process.env.BENCH_CORES) return;
  const cores = os.cpus().length;
  const shared = (core: number) =>
    fs.readFileSync(`/sys/devices/system/cpu/cpu${core}/topology/thread_siblings_list`, 'utf8').trim();
  const first = Math.floor(Math.random() * cores);
  const others = Array.from({ length: cores }, (_, i) => i).filter((core) => shared(core) !== shared(first));
  const pair = `${first},${others[Math.floor(Math.random() * others.length)] ?? first}`;
  const result = spawnSync(
    'taskset',
    ['-c', pair, 'nice', '-n', '10', process.execPath, ...process.execArgv, ...process.argv.slice(1)],
    { stdio: 'inherit', env: { ...process.env, BENCH_CORES: pair } },
  );
  process.exit(result.status ?? 1);
}

function prepareStocks(names: StockName[]): { dir: string; info: Record<string, StockInfo> } {
  const dir = path.join(work, 'bestaende');
  fs.rmSync(dir, { recursive: true, force: true });
  const info: Record<string, StockInfo> = {};
  for (const name of names) {
    writeStock(path.join(dir, name), name);
    info[name] = describeStock(path.join(dir, name));
    log(`Bestand ${name}: ${JSON.stringify(info[name])}`);
  }
  settle(dir);
  return { dir, info };
}

function metaOf(build: Build, budgetMs: number): Meta {
  return {
    build: build.label,
    date: new Date().toISOString(),
    node: execFileSync(values.node, ['--version'], { encoding: 'utf8' }).trim(),
    cpu: os.cpus()[0]!.model,
    cores: process.env.BENCH_CORES ?? '',
    fileSystem: fileSystem(work),
    budgetMs,
    loadBefore: Math.round(os.loadavg()[0]! * 100) / 100,
  };
}

function save(result: unknown): void {
  if (values.out) fs.writeFileSync(from(values.out), `${JSON.stringify(result, null, 2)}\n`);
}

/** A comparison repeats everything once per round anyway. */
const optionsFor = (stocks: string, budgetMs: number, [minSamples, minSlow]: [number, number]): RunOptions => {
  const only = values.only.split(',').filter(Boolean);
  const unknown = only.filter((name) => !GROUP_NAMES.includes(name));
  if (unknown.length > 0) throw new Error(`Unbekannte Gruppe: ${unknown.join(', ')}`);
  return { stocks, work, budgetMs, minSamples, minSlow, only, log, node: values.node };
};

async function runOnce(build: Build): Promise<void> {
  const budget = Number(values.budget ?? 2000);
  const meta = metaOf(build, budget);
  const { dir, info } = prepareStocks(['klein', 'mittel', 'gross']);
  const report: Report = { meta, stocks: info, ...(await runAll(build, optionsFor(dir, budget, [10, 3]))) };
  save(report);
  console.log(table([report]));
  const wrong = failed(report.checks);
  console.log(`\n${report.checks.length - wrong.length} von ${report.checks.length} Prüfungen in Ordnung`);
  if (wrong.length > 0) process.exitCode = 1;
}

/** What is compared, and the difference below which it does not matter to anybody. */
const COMPARED: Array<[keyof Result & string, string, number]> = [
  ['p50', 'ms', 0.1],
  ['cycles', 'Mio. Takte', 0.3],
  ['bytes', 'Byte', 1],
  ['peakMb', 'Spitze MB', 3],
  ['writtenKb', 'geschrieben kB', 1],
  ['diskKb', 'auf die Platte kB', 1],
];

async function compareBuilds(before: Build, after: Build): Promise<void> {
  const rounds = Number(values.rounds);
  const budget = Number(values.budget ?? 800);
  if (rounds < MIN_ROUNDS) log(`Unter ${MIN_ROUNDS} Runden ist kein Unterschied belegt.`);
  const meta = { before: metaOf(before, budget), after: metaOf(after, budget), rounds };
  const { dir } = prepareStocks(['klein', 'mittel', 'gross']);
  const options = { ...optionsFor(dir, budget, [5, 1]), log: () => {} };
  const measured: [Report['results'][], Report['results'][]] = [[], []];
  const groups = options.only.length > 0 ? options.only : GROUP_NAMES;
  let wrong = 0;
  for (let round = 0; round < rounds; round++) {
    const results: [Report['results'], Report['results']] = [{}, {}];
    log(`Runde ${round + 1}/${rounds}`);
    // Old and new take turns after every group, so both meet about the same heat and the same disk
    const sides = [...[before, after].entries()];
    // The second one always gets the warmer processor
    if (round % 2 === 1) sides.reverse();
    for (const group of groups) {
      for (const [side, build] of sides) {
        const run = await runAll(build, { ...options, only: [group] });
        for (const check of failed(run.checks)) {
          wrong += 1;
          log(`  PRÜFUNG FEHLGESCHLAGEN (${side === 0 ? 'alt' : 'neu'}): ${check.name}: ${check.found}`);
        }
        Object.assign(results[side]!, run.results);
      }
    }
    results.forEach((result, side) => measured[side]!.push(result));
  }
  const comparisons: Record<string, Comparison> = {};
  for (const id of Object.keys(measured[0][0]!)) {
    for (const [key, unit, floor] of COMPARED) {
      const [a, b] = measured.map((runs) => runs.map((results) => results[id]?.[key]));
      const isNumber = (value: unknown): value is number => typeof value === 'number';
      if (a!.every(isNumber) && b!.every(isNumber)) comparisons[`${id} (${unit})`] = compare(a as number[], b as number[], floor);
    }
  }
  save({ meta, comparisons, measured });
  console.log(comparisonTable(comparisons));
  if (wrong > 0) process.exitCode = 1;
}

/** What strace saw of one request: every file operation with the full path. */
interface TracedStep {
  name: 'sync' | 'rename' | 'link' | 'answer';
  file: string;
  ms: number;
}

function parseTrace(text: string): TracedStep[] {
  const unfinished = new Map<string, string>();
  const steps: TracedStep[] = [];
  for (const line of text.split('\n')) {
    const [, thread, rest] = /^(\d+) +(.*)$/.exec(line) ?? [];
    if (!thread || !rest) continue;
    if (rest.includes('<unfinished ...>')) {
      unfinished.set(thread, rest.replace(/ *<unfinished \.\.\.>/, ''));
      continue;
    }
    // The call counts from when it has returned
    const call = rest.replace(/^<\.\.\. \w+ resumed>/, () => unfinished.get(thread) ?? '');
    const ms = Number(/<([\d.]+)>$/.exec(call)?.[1] ?? 0) * 1000;
    const sync = /^f(?:data)?sync\(\d+<(.+?)>\)/.exec(call);
    const name = /^(rename|link)\w*\(.*"([^"]+)"/.exec(call);
    if (sync) steps.push({ name: 'sync', file: sync[1]!, ms });
    else if (name) steps.push({ name: name[1] as 'rename' | 'link', file: name[2]!, ms });
    else if (/^writev?\(\d+<TCP:/.test(call)) steps.push({ name: 'answer', file: '', ms });
  }
  return steps;
}

/** New names whose folder was not synced before the answer. */
function unsafeNames(steps: TracedStep[]): string[] {
  const answer = steps.findIndex((step) => step.name === 'answer');
  const before = answer === -1 ? steps : steps.slice(0, answer);
  return before.flatMap((step, i) =>
    (step.name === 'rename' || step.name === 'link') &&
    !before.slice(i + 1).some((later) => later.name === 'sync' && later.file === path.dirname(step.file))
      ? [`${step.name} ${path.basename(path.dirname(step.file))}/${path.basename(step.file)}`]
      : [],
  );
}

/** Counts fsync in a run of its own, because strace makes everything slower. */
async function measureIo(build: Build): Promise<void> {
  const saves = 20;
  const { dir } = prepareStocks(['gross']);
  const copy = path.join(work, 'kopie');
  copyStock(path.join(dir, 'gross'), copy);
  const trace = path.join(work, 'strace.txt');
  const calls = 'trace=fsync,fdatasync,rename,renameat,renameat2,link,linkat,write,writev';
  const wrapper = ['strace', '-f', '-T', '-yy', '-s', '0', '--seccomp-bpf', '-e', calls, '-o', trace];
  const server = await Server.start(build, copy, { node: values.node, wrapper });
  /** strace writes with a delay. */
  const traced = async (run: () => Promise<unknown>): Promise<TracedStep[]> => {
    await new Promise((resolve) => setTimeout(resolve, 100));
    const start = fs.statSync(trace).size;
    await run();
    await new Promise((resolve) => setTimeout(resolve, 100));
    return parseTrace(fs.readFileSync(trace).subarray(start).toString());
  };
  const saving: Record<string, object> = {};
  const unsafe: Record<string, string[]> = {};
  try {
    for (const [id, count] of [[MAP_100, 100], [MAP_1000, 1000], [MAP_5000, 5000]] as const) {
      const { map } = await json<{ map: MindmapDocument }>(server.port, 'GET', `/api/maps/${id}`);
      const typist = new Typist(server.port, id, map);
      await typist.save();
      const before = server.written();
      const steps: TracedStep[] = [];
      for (let i = 0; i < saves; i++) {
        const own = await traced(async () => {
          const { status } = await typist.save();
          if (status !== 200) throw new Error(`PUT ${id}: ${status}`);
        });
        steps.push(...own);
        (unsafe[`PUT ${count}`] ??= []).push(...unsafeNames(own));
      }
      const after = server.written();
      const times = steps.filter((step) => step.name === 'sync').map((step) => step.ms);
      saving[count] = {
        fsyncPerSave: times.length / saves,
        fsyncMsMedian: median(times),
        fsyncMsMax: Math.max(...times),
        // Some of them run at the same time, so the sum is more than what a save waits
        fsyncMsPerSave: Math.round((times.reduce((sum, ms) => sum + ms, 0) / saves) * 100) / 100,
        renamesPerSave: steps.filter((step) => step.name === 'rename').length / saves,
        linksPerSave: steps.filter((step) => step.name === 'link').length / saves,
        // Includes the answer, which also goes through write
        writtenKbPerSave: Math.round((after.all - before.all) / saves / 1000),
        diskKbPerSave: Math.round((after.disk - before.disk) / saves / 1000),
      };
      unsafe[`PUT ${count}`] = [...new Set(unsafe[`PUT ${count}`])];
    }
    const svg = '<svg></svg>';
    const other: Array<[string, string, string, object?]> = [
      ['anlegen', 'POST', '/api/maps', { id: 'neu', title: 'Neu' }],
      ['anpinnen', 'PUT', '/api/maps/neu/pin', { pinned: true }],
      ['hochladen', 'POST', '/api/maps/neu/assets', { svg, filename: 'a.svg' }],
      ['skizze-aendern', 'PUT', '/api/maps/neu/assets/a.svg', { svg }],
      ['papierkorb-hinein', 'DELETE', '/api/maps/neu'],
      ['papierkorb-zurueck', 'POST', '/api/trash/neu/restore'],
    ];
    for (const [name, method, url, body] of other) {
      unsafe[name] = unsafeNames(await traced(() => json(server.port, method, url, body)));
    }
  } finally {
    await server.stop();
    fs.rmSync(copy, { recursive: true, force: true });
  }
  const result = { saving, newNamesWithoutSyncedFolder: unsafe };
  save(result);
  console.log(JSON.stringify(result, null, 2));
}

async function profile(build: Build): Promise<void> {
  const { dir } = prepareStocks(['gross']);
  const copy = path.join(work, 'kopie');
  copyStock(path.join(dir, 'gross'), copy);
  const profiles = path.join(work, 'profile');
  const now = () => Number(process.hrtime.bigint() / 1000n);
  const result: Record<string, object> = {};
  const scenarios: Array<[string, number, (server: Server) => Promise<() => Promise<{ status: number }>>]> = [
    ['start', 0, async () => async () => ({ status: 200 })],
    ['liste', 6, async (server) => () => request(server.port, 'GET', '/api/maps')],
    ['karte-5000', 60, async (server) => () => request(server.port, 'GET', `/api/maps/${MAP_5000}`)],
    ['speichern-5000', 25, async (server) => {
      const { map } = await json<{ map: MindmapDocument }>(server.port, 'GET', `/api/maps/${MAP_5000}`);
      return new Typist(server.port, MAP_5000, map).save;
    }],
  ];
  for (const [name, count, prepare] of scenarios) {
    fs.rmSync(profiles, { recursive: true, force: true });
    const begin = now();
    const server = await Server.start(build, copy, {
      node: values.node,
      nodeArgs: ['--cpu-prof', `--cpu-prof-dir=${profiles}`],
    });
    let from = begin;
    let to = now();
    try {
      const once = await prepare(server);
      if (count > 0) {
        for (let i = 0; i < 3; i++) await once();
        from = now();
        for (let i = 0; i < count; i++) {
          const { status } = await once();
          if (status !== 200) throw new Error(`${name}: ${status}`);
        }
        to = now();
      }
    } finally {
      await server.stop();
    }
    const file = fs.readdirSync(profiles).find((entry) => entry.endsWith('.cpuprofile'))!;
    const recorded = JSON.parse(fs.readFileSync(path.join(profiles, file), 'utf8')) as Profile;
    result[name] = topFunctions(recorded, from, to, build.root);
  }
  fs.rmSync(copy, { recursive: true, force: true });
  save(result);
  console.log(JSON.stringify(result, null, 2));
}

async function typing(build: Build): Promise<void> {
  const results = [];
  for (const letterMs of [120, 600]) {
    for (const answerMs of [50, 150, 300, 1500]) results.push(await measureTyping(build.root, answerMs, letterMs));
  }
  save(results);
  console.table(results);
}

const CONTAINER = 'mindmap-bench';

/** Does the server get along with the memory it has in real use (docker-compose.yml)? */
async function container(image: string): Promise<void> {
  const docker = (...options: string[]) => execFileSync('docker', options, { encoding: 'utf8' }).trim();
  const { dir } = prepareStocks(['gross']);
  const copy = path.join(work, 'kopie');
  copyStock(path.join(dir, 'gross'), copy);
  fs.chmodSync(copy, 0o777);
  const steps: Array<Record<string, unknown>> = [];
  const state = () => JSON.parse(docker('inspect', CONTAINER, '--format', '{{json .State}}')) as Record<string, unknown>;
  /** Of the server alone: the numbers of the container contain files the system could drop at any time. */
  const memory = (): Record<string, number> | null => {
    try {
      const status = docker('exec', CONTAINER, 'sh', '-c', 'cat /proc/$(pidof node)/status');
      const mb = (name: string) => Math.round(Number(new RegExp(`${name}:\\s+(\\d+)`).exec(status)![1]) / 1000);
      return { peak: mb('VmHWM'), now: mb('VmRSS'), ownNow: mb('RssAnon'), swap: mb('VmSwap') };
    } catch {
      return null;
    }
  };

  /** Everything twice in a new container. A server that runs out of memory ends, then the next step has its own. */
  const step = async (heap: string, name: string, once: (port: number) => Promise<unknown>) => {
    const port = await freePort();
    docker(
      'run', '-d', '--init', '--name', CONTAINER, '--cpus=2', '--memory=256m', '--memory-swap=256m',
      ...(heap === 'image' ? [] : ['-e', `NODE_OPTIONS=${heap === 'ohne' ? '' : `--max-old-space-size=${heap}`}`]),
      '-p', `127.0.0.1:${port}:8109`, '-v', `${copy}:/data`, image,
    );
    try {
      const begin = performance.now();
      let healthy = false;
      while (!healthy && performance.now() - begin < 60_000 && state().Running === true) {
        healthy = await request(port, 'GET', '/api/health').then(({ status }) => status === 200, () => false);
        if (!healthy) await new Promise((resolve) => setTimeout(resolve, 25));
      }
      const startMs = Math.round(performance.now() - begin);
      const ms: number[] = [];
      let error = healthy ? undefined : 'nicht gestartet';
      for (let i = 0; i < 2 && !error; i++) {
        const requested = performance.now();
        await once(port).catch((reason: Error) => (error = reason.message));
        ms.push(Math.round(performance.now() - requested));
      }
      const used = memory();
      const { Running, OOMKilled, ExitCode } = state();
      const logs = spawnSync('docker', ['logs', '--tail', '60', CONTAINER], { encoding: 'utf8' });
      error ??= /FATAL ERROR.*|.*out of memory.*/i.exec(logs.stderr + logs.stdout)?.[0];
      steps.push({ heap, name, startMs, ms, memory: used, Running, OOMKilled, ExitCode, error });
      log(JSON.stringify(steps.at(-1)));
    } finally {
      docker('rm', '-f', CONTAINER);
    }
  };

  const get = (url: string) => async (port: number) => {
    const { status } = await request(port, 'GET', url);
    if (status !== 200) throw new Error(`Status ${status}`);
  };
  const save5000 = async (port: number) => {
    const { map } = await json<{ map: MindmapDocument }>(port, 'GET', `/api/maps/${MAP_5000}`);
    const { status } = await new Typist(port, MAP_5000, map).save();
    if (status !== 200) throw new Error(`Status ${status}`);
  };
  const form = { ...imageForm(Buffer.alloc(LARGEST_IMAGE, 7)), keep: true };
  const upload = async (port: number) => {
    const answers = await Promise.all(
      Array.from({ length: 10 }, () => request(port, 'POST', `/api/maps/${MAP_1000}/assets`, form)),
    );
    for (const { status, body } of answers) {
      if (status !== 201) throw new Error(`Status ${status}`);
      const { attachment } = JSON.parse(body.toString()) as { attachment: { filename: string } };
      fs.rmSync(path.join(copy, MAP_1000, 'assets', attachment.filename));
    }
  };
  const actions: Record<string, (port: number) => Promise<unknown>> = {
    liste: get('/api/maps'),
    suche: get('/api/search?q=energie'),
    verlauf: get(`/api/maps/${MAP_5000}/history`),
    speichern: save5000,
    hochladen: upload,
    zip: get('/api/export/zip'),
  };
  actions.zugleich = (port) => Promise.all(Object.values(actions).slice(0, 6).map((action) => action(port)));
  const only = values.only.split(',').filter(Boolean);
  const names = Object.keys(actions).filter((name) => only.length === 0 || only.includes(name));

  addMoreImages(copy, 150);
  settle(copy);
  try {
    for (const heap of values.heap.split(',')) for (const name of names) await step(heap, name, actions[name]!);
  } finally {
    fs.rmSync(copy, { recursive: true, force: true });
  }
  save(steps);
  console.table(steps.map(({ memory: used, ...rest }) => ({ ...rest, ...(used as object) })));
}

async function main(): Promise<void> {
  const needed = { run: 1, compare: 2, io: 1, profile: 1, typing: 1, container: 1, table: 1 }[command ?? ''];
  if (needed === undefined || args.length < needed) {
    console.error(USAGE);
    process.exitCode = 2;
    return;
  }
  if (command === 'table') {
    return console.log(table(args.map((file) => JSON.parse(fs.readFileSync(from(file), 'utf8')) as Report)));
  }
  pin();
  fs.mkdirSync(work, { recursive: true });
  log(`Dateisystem ${fileSystem(work)}, Kerne ${process.env.BENCH_CORES}`);
  if (command === 'container') return container(args[0]!);
  const builds = args.map((root) => openBuild(from(root)));
  if (command === 'run') return runOnce(builds[0]!);
  if (command === 'compare') return compareBuilds(builds[0]!, builds[1]!);
  if (command === 'io') return measureIo(builds[0]!);
  if (command === 'profile') return profile(builds[0]!);
  return typing(builds[0]!);
}

await main();
// Kept connections would hold the process
process.exit();
