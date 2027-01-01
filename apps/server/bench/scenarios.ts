import * as fs from 'node:fs';
import * as path from 'node:path';
import type { MindmapDocument } from '@mindmap/core';
import {
  FREQUENT_TERM,
  IMAGES_IN_MAP,
  LARGEST_IMAGE,
  LARGE_IMAGE,
  MAP_100,
  MAP_1000,
  MAP_5000,
  MAP_IMAGES,
  MISSING_TERM,
  RARE_COUNT,
  RARE_TERM,
  SMALL_IMAGE,
  addMoreImages,
  makeImage,
  makeSketch,
  seeded,
  type StockName,
} from './data.js';
import { Probe, json, request, type Answer, type RequestOptions } from './http.js';
import { ClockRate, Server, copyStock, settle, type Build, type StartOptions } from './server.js';
import { cpuCost, summarize, type Result } from './stats.js';

export interface Check {
  name: string;
  ok: boolean;
  found: string | number;
}

export interface Run {
  results: Record<string, Result>;
  checks: Check[];
}

export interface RunOptions extends StartOptions {
  /** Folder with the prepared collections, never changed by a run. */
  stocks: string;
  /** Folder for the copies that the servers change. */
  work: string;
  /** How long one scenario is repeated. Slow ones still get `minSamples`, very slow ones `minSlow`. */
  budgetMs: number;
  minSamples: number;
  minSlow: number;
  /** Only these groups, all if empty. */
  only: string[];
  log: (line: string) => void;
}

const MAX_SAMPLES = 200;
const COMPRESSED = { 'accept-encoding': 'br, gzip' };
/** Above this, one untimed request is enough to warm up. */
const SLOW_MS = 300;
const WARMUPS = 5;
const VERY_SLOW_MS = 1000;

/** A history with at least this many versions counts as full. It is never much fuller. */
const FULL = 85;

class Bench {
  constructor(
    readonly run: Run,
    readonly server: Server,
    readonly dataDir: string,
    readonly options: RunOptions,
  ) {}

  get port(): number {
    return this.server.port;
  }

  check(name: string, ok: boolean, found: string | number): void {
    this.run.checks.push({ name, ok, found });
    if (!ok) this.options.log(`  PRÜFUNG FEHLGESCHLAGEN: ${name}: ${found}`);
  }

  /** Repeats `once`, first a few times to warm up, and keeps the time of every answer. */
  async measure(
    id: string,
    once: (i: number) => Promise<Answer>,
    limits: { max?: number; warmups?: number } = {},
  ): Promise<Result> {
    const max = limits.max ?? MAX_SAMPLES;
    let i = 0;
    let slowest = 0;
    for (let warm = 0; warm < (limits.warmups ?? WARMUPS) && slowest < SLOW_MS; warm++) {
      slowest = Math.max(slowest, (await once(i++)).ms);
    }
    const min = slowest > VERY_SLOW_MS ? this.options.minSlow : this.options.minSamples;
    const times: number[] = [];
    let last: Answer | undefined;
    this.server.resetPeak();
    const clock = new ClockRate();
    const cpu = this.server.cpuMs();
    const begin = performance.now();
    while (times.length < max && (times.length < min || performance.now() - begin < this.options.budgetMs)) {
      last = await once(i++);
      if (last.status >= 300 && last.status !== 304) throw new Error(`${id}: Status ${last.status} ${last.body.toString()}`);
      times.push(last.ms);
    }
    const memory = this.server.memory();
    const result: Result = {
      ...summarize(times),
      ...cpuCost(this.server.cpuMs() - cpu, times.length, clock.stop()),
      bytes: last!.bytes,
      encoding: last!.headers['content-encoding'] ?? '-',
      rssMb: memory.rss,
      peakMb: memory.peak,
    };
    this.add(id, result);
    return result;
  }

  add(id: string, result: Result): void {
    this.run.results[id] = result;
    this.options.log(`  ${id}: p50 ${result.p50} ms, p95 ${result.p95} ms, n ${result.n}`);
  }

  get(path: string, options?: RequestOptions): () => Promise<Answer> {
    return () => request(this.port, 'GET', path, options);
  }

  /** Like a browser that still has the last answer. Without an ETag it gets everything again. */
  async getAgain(path: string): Promise<() => Promise<Answer>> {
    const { etag } = (await request(this.port, 'GET', path)).headers;
    return this.get(path, { headers: { 'if-none-match': etag ?? 'W/"-"' } });
  }

  async map(id: string): Promise<MindmapDocument> {
    return (await json<{ map: MindmapDocument }>(this.port, 'GET', `/api/maps/${id}`)).map;
  }
}

/** Saves a map again and again with another text in one node, like somebody typing. */
export class Typist {
  private readonly before: string;
  private readonly after: string;
  text = '';
  count = 0;

  constructor(
    private readonly port: number,
    readonly id: string,
    doc: MindmapDocument,
    public revision = doc.revision,
  ) {
    const nodes = { ...doc.nodes };
    const edited = Object.values(nodes)[3]!;
    nodes[edited.id] = { ...edited, text: '@@TEXT@@' };
    [this.before, this.after] = JSON.stringify({ ...doc, nodes }).split('@@TEXT@@') as [string, string];
  }

  /** Like an app that only wants to know what the server has changed. */
  saveBriefly = (): Promise<Answer> => this.save({ prefer: 'return=minimal' });

  save = async (headers: Record<string, string> = {}): Promise<Answer> => {
    this.text = `Getippt ${++this.count}`;
    const body = Buffer.from(
      `{"map":${this.before}${this.text}${this.after},"expectedRevision":${this.revision}}`,
    );
    const answer = await request(this.port, 'PUT', `/api/maps/${this.id}`, { body, headers });
    if (answer.status === 200) this.revision += 1;
    return answer;
  };
}

/** An image the way the Mac app sends it. */
export function imageForm(image: Buffer): { body: Buffer; headers: Record<string, string> } {
  const boundary = 'mindmap-bench-boundary';
  const body = Buffer.concat([
    Buffer.from(`--${boundary}\r\nContent-Disposition: form-data; name="type"\r\n\r\nimage\r\n--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="foto.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`),
    image,
    Buffer.from(`\r\n--${boundary}--\r\n`),
  ]);
  return { body, headers: { 'content-type': `multipart/form-data; boundary=${boundary}` } };
}

const historyOf = (dataDir: string, id: string) =>
  fs.readdirSync(path.join(dataDir, id, '.history')).filter((name) => name.endsWith('.json')).length;

async function reading(bench: Bench): Promise<void> {
  const { maps } = await json<{ maps: Array<{ id: string; nodeCount: number }> }>(bench.port, 'GET', '/api/maps');
  bench.check('Liste groß: 500 Karten', maps.length === 500, maps.length);
  await bench.measure('liste/gross', bench.get('/api/maps'));
  await bench.measure('liste/gross/br', bench.get('/api/maps', { headers: COMPRESSED }));
  for (const [id, count] of [[MAP_100, 100], [MAP_1000, 1000], [MAP_5000, 5000]] as const) {
    const nodes = Object.keys((await bench.map(id)).nodes).length;
    bench.check(`GET ${id}: Knoten`, nodes === count, nodes);
    await bench.measure(`karte/${count}`, bench.get(`/api/maps/${id}`));
    await bench.measure(`karte/${count}/br`, bench.get(`/api/maps/${id}`, { headers: COMPRESSED }));
    await bench.measure(`karte/${count}/unveraendert`, await bench.getAgain(`/api/maps/${id}`));
  }
}

async function writing(bench: Bench): Promise<void> {
  for (const [id, count] of [[MAP_100, 100], [MAP_1000, 1000], [MAP_5000, 5000]] as const) {
    const doc = await bench.map(id);
    const before = historyOf(bench.dataDir, id);
    const typist = new Typist(bench.port, id, doc);
    const written = bench.server.written();
    const result = await bench.measure(`speichern/${count}`, () => typist.save());
    const now = bench.server.written();
    const saves = typist.count;
    result.writtenKb = Math.round((now.all - written.all) / saves / 1000);
    result.diskKb = Math.round((now.disk - written.disk) / saves / 1000);
    await bench.measure(`speichern/${count}/kurz`, typist.saveBriefly);
    const after = await bench.map(id);
    const history = historyOf(bench.dataDir, id);
    bench.check(
      `PUT ${id}: Revision, Text und Knotenzahl`,
      after.revision === doc.revision + typist.count &&
        Object.values(after.nodes)[3]!.text === typist.text &&
        Object.keys(after.nodes).length === count,
      `${after.revision - doc.revision} von ${typist.count}`,
    );
    bench.check(
      `PUT ${id}: map.md ist neu`,
      fs.readFileSync(path.join(bench.dataDir, id, 'map.md'), 'utf8').includes(typist.text),
      typist.text,
    );
    if (count === 5000) {
      // Work that saving leaves to the next search must not make both together slower
      await bench.measure('speichern/5000-dann-suchen', async () => {
        const saved = await typist.save();
        const found = await request(bench.port, 'GET', `/api/search?q=${encodeURIComponent(typist.text)}`, { keep: true });
        if (!found.body.includes(id)) throw new Error('Suche findet das Gespeicherte nicht');
        return { ...saved, ms: saved.ms + found.ms };
      });
    }
    if (count === 1000) {
      await bench.measure('verlauf/nach-speichern/1000', async () => {
        await typist.save();
        return request(bench.port, 'GET', `/api/maps/${id}/history`);
      });
    }
    bench.check(`PUT ${id}: Verlauf bleibt voll`, before >= FULL && history >= FULL - 10, `${before} → ${history}`);
  }
}

async function folders(bench: Bench): Promise<void> {
  const create = (id: string, map?: unknown) =>
    request(bench.port, 'POST', '/api/maps', { body: JSON.stringify({ id, title: 'Neu', map }) });
  const source = await bench.map(MAP_1000);
  await bench.measure('anlegen/leer', (i) => create(`leer-${i}`), { max: 40 });
  await bench.measure('anlegen/1000', (i) => create(`neu-${i}`, source), { max: 40 });
  // The big one with its history is the same folder again and again
  await measurePair(
    bench,
    ['papierkorb/hinein', () => request(bench.port, 'DELETE', `/api/maps/${MAP_1000}`)],
    ['papierkorb/zurueck', () => request(bench.port, 'POST', `/api/trash/${MAP_1000}/restore`)],
  );
  const back = await bench.map(MAP_1000);
  bench.check('Aus dem Papierkorb: Knoten', Object.keys(back.nodes).length === 1000, Object.keys(back.nodes).length);
}

/** Two requests that undo each other, each measured on its own. */
async function measurePair(
  bench: Bench,
  ...steps: Array<[string, () => Promise<Answer>]>
): Promise<void> {
  const times = steps.map((): number[] => []);
  const cpu = steps.map(() => 0);
  const last: Answer[] = [];
  const clock = new ClockRate();
  const begin = performance.now();
  for (let i = 0; i < MAX_SAMPLES && (i <= bench.options.minSamples || performance.now() - begin < bench.options.budgetMs * steps.length); i++) {
    for (const [step, [id, once]] of steps.entries()) {
      const before = bench.server.cpuMs();
      const answer = await once();
      if (answer.status >= 300) throw new Error(`${id}: Status ${answer.status} ${answer.body.toString()}`);
      last[step] = answer;
      if (i === 0) continue;
      times[step]!.push(answer.ms);
      cpu[step]! += bench.server.cpuMs() - before;
    }
  }
  const ghz = clock.stop();
  steps.forEach(([id], step) => {
    const result = summarize(times[step]!);
    bench.add(id, { ...result, ...cpuCost(cpu[step]!, result.n, ghz), bytes: last[step]!.bytes });
  });
}

async function history(bench: Bench): Promise<void> {
  for (const [id, count] of [[MAP_100, 100], [MAP_1000, 1000], [MAP_5000, 5000]] as const) {
    const url = `/api/maps/${id}/history`;
    // Later on the server may remember it, so the first time counts on its own
    const probe = await Probe.start(bench.port);
    const clock = new ClockRate();
    const cpu = bench.server.cpuMs();
    const first = await request(bench.port, 'GET', url, { keep: true });
    const cost = cpuCost(bench.server.cpuMs() - cpu, 1, clock.stop());
    const blocked = Math.max(...(await probe.stop()));
    bench.add(`verlauf/erstes-oeffnen/${count}`, { ...summarize([first.ms]), ...cost, bytes: first.bytes });
    bench.add(`verlauf/erstes-oeffnen/${count}/laengste-blockade`, summarize([blocked]));
    const { versions } = JSON.parse(first.body.toString()) as { versions: Array<{ versionId: string; nodeCount: number }> };
    bench.check(`Verlauf ${id}: voll`, versions.length >= FULL && versions[50]!.nodeCount === count, versions.length);
    await bench.measure(`verlauf/liste/${count}`, bench.get(url));
    await bench.measure(`verlauf/version/${count}`, bench.get(`${url}/${versions[50]!.versionId}`));
  }
}

async function search(bench: Bench): Promise<void> {
  const ask = (term: string) => `/api/search?q=${encodeURIComponent(term)}&limit=50`;
  const results = async (term: string) =>
    (await json<{ results: unknown[] }>(bench.port, 'GET', ask(term))).results.length;
  const terms = [
    ['1-zeichen', 'e', 50],
    ['2-zeichen', 'en', 50],
    ['3-zeichen', 'ene', 50],
    ['haeufig', FREQUENT_TERM, 50],
    ['zwei-woerter', `${FREQUENT_TERM} prüfung`, 50],
    ['selten', RARE_TERM, RARE_COUNT],
    ['kein-treffer', MISSING_TERM, 0],
  ] as const;
  for (const [name, term, expected] of terms) {
    const found = await results(term);
    bench.check(`Suche ${name}: Treffer`, found === expected, found);
    await bench.measure(`suche/${name}`, bench.get(ask(term)));
  }
  const stats = await json<{ indexedMaps: number; indexedNodes: number }>(bench.port, 'POST', '/api/search/rebuild');
  bench.check('Neuaufbau der Suche: Karten', stats.indexedMaps === 500, `${stats.indexedMaps} Karten, ${stats.indexedNodes} Knoten`);
  await bench.measure('suche/neuaufbau', () => request(bench.port, 'POST', '/api/search/rebuild'));
}

async function images(bench: Bench): Promise<void> {
  const url = `/api/maps/${MAP_IMAGES}/assets`;
  const names = Array.from({ length: IMAGES_IN_MAP }, (_, i) => `bild-${i + 1}.jpg`);
  const large = `bild-${IMAGES_IN_MAP + 1}.jpg`;
  const original = fs.readFileSync(path.join(bench.dataDir, MAP_IMAGES, 'assets', large));
  const loaded = await request(bench.port, 'GET', `${url}/${large}`, { keep: true });
  bench.check('Bild 3 MB kommt unverändert an', loaded.body.equals(original) && original.length === LARGE_IMAGE, loaded.bytes);
  await bench.measure('bild/200kB', bench.get(`${url}/${names[0]}`));
  await bench.measure('bild/200kB/unveraendert', await bench.getAgain(`${url}/${names[0]}`));
  await bench.measure('bild/3MB', bench.get(`${url}/${large}`));

  let complete = true;
  await bench.measure('bild/20-parallel', async () => {
    const begin = performance.now();
    const answers = await Promise.all(names.map((name) => request(bench.port, 'GET', `${url}/${name}`)));
    complete &&= answers.every((answer) => answer.status === 200 && answer.bytes === SMALL_IMAGE);
    return { ...answers[0]!, ms: performance.now() - begin, bytes: answers.reduce((sum, answer) => sum + answer.bytes, 0) };
  });
  bench.check('20 Bilder parallel: alle vollständig', complete, String(complete));

  const random = seeded(9);
  const uploaded: string[] = [];
  const upload = (size: number) => {
    const image = makeImage(random, size);
    const options = { ...imageForm(image), keep: true };
    return async () => {
      const answer = await request(bench.port, 'POST', `/api/maps/${MAP_1000}/assets`, options);
      if (answer.status === 201) {
        uploaded.push((JSON.parse(answer.body.toString()) as { attachment: { filename: string } }).attachment.filename);
      }
      return answer;
    };
  };
  const folder = path.join(bench.dataDir, MAP_1000, 'assets');
  await bench.measure('hochladen/200kB', upload(SMALL_IMAGE), { max: 40 });
  const sizeSmall = fs.statSync(path.join(folder, uploaded[0]!)).size;
  await bench.measure('hochladen/3MB', upload(LARGE_IMAGE), { max: 25 });
  const sizeLarge = fs.statSync(path.join(folder, uploaded.at(-1)!)).size;
  bench.check('Hochgeladene Bilder vollständig', sizeSmall === SMALL_IMAGE && sizeLarge === LARGE_IMAGE, `${sizeSmall}, ${sizeLarge}`);

  const largest = upload(LARGEST_IMAGE);
  let whole = true;
  await bench.measure(
    'hochladen/10-parallel-15MB',
    async () => {
      const begin = performance.now();
      const answers = await Promise.all(Array.from({ length: 10 }, largest));
      const ms = performance.now() - begin;
      for (const name of uploaded.splice(-10)) {
        whole &&= fs.statSync(path.join(folder, name)).size === LARGEST_IMAGE;
        fs.rmSync(path.join(folder, name));
      }
      return { ...answers[0]!, ms };
    },
    { max: 5, warmups: 1 },
  );
  bench.check('10 Uploads zugleich: alle vollständig', whole, String(whole));

  // Nothing shows these images, so the whole history is searched before one is really deleted
  await bench.measure('loeschen/bild', () => request(bench.port, 'DELETE', `/api/maps/${MAP_1000}/assets/${uploaded.pop()!}`), {
    max: uploaded.length - 1,
    warmups: 1,
  });
  const left = fs.readdirSync(folder).length;
  bench.check('Gelöschte Bilder sind weg', left === uploaded.length, `${left} übrig`);

  const svg = makeSketch(random, 50_000);
  const sketches: string[] = [];
  await bench.measure(
    'skizze/anlegen-50kB',
    async () => {
      const body = JSON.stringify({ type: 'sketch', svg, width: 800, height: 600 });
      const answer = await request(bench.port, 'POST', `/api/maps/${MAP_1000}/assets`, { body, keep: true });
      sketches.push((JSON.parse(answer.body.toString()) as { attachment: { filename: string } }).attachment.filename);
      return answer;
    },
    { max: 40 },
  );
  const sketch = `/api/maps/${MAP_1000}/assets/${sketches[0]}`;
  await bench.measure('skizze/aendern-50kB', () => request(bench.port, 'PUT', sketch, { body: JSON.stringify({ svg }) }), { max: 40 });
  await bench.measure('skizze/laden-50kB', bench.get(sketch));
}

async function files(bench: Bench, build: Build): Promise<void> {
  const web = path.join(build.root, 'apps/web/dist');
  const script = fs
    .readdirSync(path.join(web, 'assets'))
    .filter((name) => name.endsWith('.js'))
    .sort((a, b) => fs.statSync(path.join(web, 'assets', b)).size - fs.statSync(path.join(web, 'assets', a)).size)[0]!;
  for (const [name, url, file] of [
    ['index', '/', 'index.html'],
    ['js', `/assets/${script}`, `assets/${script}`],
    ['schrift', '/fonts/InterVariable.woff2', 'fonts/InterVariable.woff2'],
  ] as const) {
    const plain = await request(bench.port, 'GET', url, { keep: true });
    bench.check(`Datei ${name} stimmt`, plain.body.equals(fs.readFileSync(path.join(web, file))), plain.bytes);
    await bench.measure(`datei/${name}`, bench.get(url));
    await bench.measure(`datei/${name}/br`, bench.get(url, { headers: COMPRESSED }));
  }
}

/** One backup, while /api/health is asked all the time. `megabytes` is the name, not the exact size. */
async function backup(bench: Bench, megabytes: number): Promise<void> {
  const maps = fs.readdirSync(bench.dataDir).filter((name) => fs.existsSync(path.join(bench.dataDir, name, 'map.json')));
  const images = maps.reduce((sum, id) => sum + fs.readdirSync(path.join(bench.dataDir, id, 'assets')).length, 0);
  const times: number[] = [];
  const blocked: number[] = [];
  let answer: Answer | undefined;
  bench.server.resetPeak();
  const clock = new ClockRate();
  const cpu = bench.server.cpuMs();
  const repeats = bench.options.budgetMs >= 2000 && megabytes < 100 ? 3 : 1;
  for (let i = 0; i < repeats; i++) {
    const probe = await Probe.start(bench.port);
    answer = await request(bench.port, 'GET', '/api/export/zip');
    blocked.push(Math.max(...(await probe.stop())));
    times.push(answer.ms);
  }
  const memory = bench.server.memory();
  const entries = answer!.body.readUInt16LE(answer!.body.length - 12);
  bench.check(`ZIP ${megabytes} MB: Einträge`, answer!.status === 200 && entries === maps.length * 2 + images, `${entries} bei ${maps.length} Karten und ${images} Bildern`);
  bench.add(`zip/${megabytes}MB`, {
    ...summarize(times),
    ...cpuCost(bench.server.cpuMs() - cpu, repeats, clock.stop()),
    bytes: answer!.bytes,
    rssMb: memory.rss,
    peakMb: memory.peak,
  });
  bench.add(`zip/${megabytes}MB/laengste-blockade`, summarize(blocked));
}

/** One person types in the map with 5,000 nodes, others read and search. */
async function mixed(bench: Bench): Promise<void> {
  const typist = new Typist(bench.port, MAP_5000, await bench.map(MAP_5000));
  await typist.save();
  const end = performance.now() + Math.max(4000, bench.options.budgetMs * 4);
  const times: Record<string, number[]> = {};
  const note = (name: string, answer: Answer) => {
    if (answer.status >= 300) throw new Error(`${name}: Status ${answer.status} ${answer.body.toString()}`);
    (times[name] ??= []).push(answer.ms);
  };
  const loop = async (wait: (ms: number) => number, requests: Array<[string, () => Promise<Answer>]>) => {
    for (let i = 0; performance.now() < end; i++) {
      const [name, once] = requests[i % requests.length]!;
      const answer = await once();
      note(name, answer);
      await new Promise((resolve) => setTimeout(resolve, wait(answer.ms)));
    }
  };
  bench.server.resetPeak();
  const begin = performance.now();
  const cpu = bench.server.cpuMs();
  await Promise.all([
    loop((ms) => Math.max(0, 500 - ms), [['speichern-5000', () => typist.save()]]),
    loop(() => 40, [
      ['health', bench.get('/api/health')],
      ['karte-100', bench.get(`/api/maps/${MAP_100}`)],
      ['suche', bench.get(`/api/search?q=${FREQUENT_TERM}`)],
    ]),
    loop(() => 2000, [['liste', bench.get('/api/maps')]]),
  ]);
  const load = (bench.server.cpuMs() - cpu) / (performance.now() - begin);
  const memory = bench.server.memory();
  for (const [name, values] of Object.entries(times)) bench.add(`gemischt/${name}`, summarize(values));
  Object.assign(bench.run.results['gemischt/speichern-5000']!, {
    rssMb: memory.rss,
    peakMb: memory.peak,
    serverLoad: Math.round(load * 100) / 100,
  });
}

interface Group {
  name: string;
  /** Needs its own copy of the collection. */
  changes: boolean;
  run: (bench: Bench, build: Build) => Promise<void>;
  prepare?: (dataDir: string) => void;
}

const GROUPS: Group[] = [
  { name: 'lesen', changes: false, run: reading },
  { name: 'suche', changes: false, run: search },
  { name: 'verlauf', changes: false, run: history },
  { name: 'dateien', changes: false, run: files },
  { name: 'zip50', changes: false, run: (bench) => backup(bench, 50) },
  { name: 'schreiben', changes: true, run: writing },
  { name: 'ordner', changes: true, run: folders },
  { name: 'bilder', changes: true, run: images },
  { name: 'gemischt', changes: true, run: mixed },
  { name: 'zip200', changes: true, run: (bench) => backup(bench, 200), prepare: (dir) => addMoreImages(dir, 150) },
];
export const GROUP_NAMES = ['start', ...GROUPS.map((group) => group.name)];

const STARTS = 5;

/** The first search waits until the server knows all maps, whenever it does that. */
const ready = (server: Server) => json<{ results: unknown[] }>(server.port, 'GET', `/api/search?q=${RARE_TERM}`);

async function starting(run: Run, build: Build, stock: StockName, options: RunOptions): Promise<void> {
  const dataDir = path.join(options.stocks, stock);
  const mean = (values: number[]) =>
    Math.round((values.reduce((sum, value) => sum + value, 0) / values.length) * 100) / 100;
  const first: Server[] = [];
  const all: Array<{ ms: number; cpuMs: number; ghz: number; rss: number; peak: number }> = [];
  for (let i = 0; i < STARTS; i++) {
    const clock = new ClockRate();
    const server = await Server.start(build, dataDir, options);
    const begin = performance.now();
    const { results } = await ready(server);
    const ms = server.startMs + performance.now() - begin;
    first.push(server);
    all.push({ ms, cpuMs: server.cpuMs(), ghz: clock.stop() ?? NaN, ...server.memory() });
    const bench = new Bench(run, server, dataDir, options);
    if (i === STARTS - 1) {
      bench.check(`Start ${stock}: Suche findet`, results.length === RARE_COUNT, results.length);
      if (stock !== 'gross') await bench.measure(`liste/${stock}`, bench.get('/api/maps'));
    }
    await server.stop();
  }
  const sum = (values: number[]) => values.reduce((total, value) => total + value, 0);
  run.results[`start/${stock}`] = {
    ...summarize(first.map((server) => server.startMs)),
    ...cpuCost(sum(first.map((server) => server.startCpuMs)), STARTS, mean(first.map((server) => server.startGhz ?? NaN)) || undefined),
    rssMb: mean(first.map((server) => server.startRssMb)),
    peakMb: mean(first.map((server) => server.startPeakMb)),
  };
  run.results[`start/${stock}/bis-suche`] = {
    ...summarize(all.map(({ ms }) => ms)),
    ...cpuCost(sum(all.map(({ cpuMs }) => cpuMs)), STARTS, mean(all.map(({ ghz }) => ghz)) || undefined),
    rssMb: mean(all.map(({ rss }) => rss)),
    peakMb: mean(all.map(({ peak }) => peak)),
  };
}

/** Runs all groups once. Every group gets a fresh server, so no group sees the memory of another one. */
export async function runAll(build: Build, options: RunOptions): Promise<Run> {
  const run: Run = { results: {}, checks: [] };
  const wanted = (name: string) => options.only.length === 0 || options.only.includes(name);

  if (wanted('start')) {
    options.log(`${build.label}: start`);
    // The very first start also reads node and all modules from disk
    await (await Server.start(build, path.join(options.stocks, 'klein'), options)).stop();
    for (const stock of ['klein', 'mittel', 'gross'] as const) await starting(run, build, stock, options);
  }

  const copy = path.join(options.work, 'kopie');
  for (const group of GROUPS.filter((candidate) => wanted(candidate.name))) {
    options.log(`${build.label}: ${group.name}`);
    let dataDir = path.join(options.stocks, 'gross');
    if (group.changes) {
      copyStock(dataDir, copy);
      dataDir = copy;
      group.prepare?.(copy);
      settle(copy);
    }
    const server = await Server.start(build, dataDir, options);
    try {
      await ready(server);
      await group.run(new Bench(run, server, dataDir, options), build);
    } finally {
      await server.stop();
    }
  }
  fs.rmSync(copy, { recursive: true, force: true });
  return run;
}
