import * as fs from 'node:fs';
import * as path from 'node:path';
import {
  computeLayout,
  generateMarkdown,
  type MindmapDocument,
  type MindmapNode,
  type NodeAttachment,
  type NodeColorId,
} from '@mindmap/core';

/** All content is invented. The same seed always gives the same maps, apart from the times in them. */
export type Random = () => number;

export function seeded(seed: number): Random {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const pick = <T>(random: Random, list: readonly T[]): T => list[Math.floor(random() * list.length)]!;

const WORDS = (
  'Energie Impuls Übung Prüfung Kräfte Lösung Masse Größe Fläche Messung Äquator Straße Wärme Entropie ' +
  'Ableitung Integral Vektor Matrix Folge Reihe Grenzwert Beispiel Skizze Merksatz Versuch Aufbau Ergebnis ' +
  'Garten Küche Einkauf Regal Farbe Fenster Werkzeug Termin Liste Idee Entwurf Plan Kapitel Abschnitt ' +
  'schnell langsam wichtig offen fertig später täglich ähnlich möglich zusätzlich und oder mit ohne für über'
).split(' ');
const EMOJI = ['🚀', '✅', '📚', '🌱', '⚠️', '👩‍🔬', '🧪'];
const FORMULAS = [
  '$E = mc^2$',
  '$\\int_0^1 x^2\\,dx$',
  '$$\\sum_{k=0}^{n} \\binom{n}{k} = 2^n$$',
  '$\\vec F = m \\cdot \\vec a$',
  '$\\alpha + \\beta \\le \\pi$',
];
const COLORS: NodeColorId[] = ['blue', 'teal', 'green', 'amber', 'orange', 'red', 'purple', 'slate'];

/** In many nodes, in exactly RARE_COUNT nodes of every collection, and in none. */
export const FREQUENT_TERM = 'energie';
export const RARE_TERM = 'quastenflosser';
export const MISSING_TERM = 'xyzzyq';
export const RARE_COUNT = 3;

const words = (random: Random, count: number): string =>
  Array.from({ length: count }, () => pick(random, WORDS)).join(' ');

const hex = (random: Random, length: number): string =>
  Array.from({ length }, () => Math.floor(random() * 16).toString(16)).join('');

function nodeText(random: Random): string {
  const kind = random();
  if (kind < 0.08) return `${words(random, 2)} ${pick(random, FORMULAS)}`;
  if (kind < 0.14) return `${pick(random, EMOJI)} ${words(random, 3)}`;
  if (kind < 0.18) return `${words(random, 4)}\n${words(random, 5)}`;
  if (kind < 0.21) return `${words(random, 2)} https://example.org/${hex(random, 8)}`;
  return words(random, 1 + Math.floor(random() * 6));
}

export function makeMap(random: Random, id: string, nodeCount: number, at: number): MindmapDocument {
  const time = new Date(at).toISOString();
  const nodes: Record<string, MindmapNode> = {};
  const order: MindmapNode[] = [];
  for (let i = 0; i < nodeCount; i++) {
    // Later nodes mostly hang below recent ones, so branches get deep as well as wide
    const recent = random() < 0.6 ? Math.max(0, i - 12) : 0;
    const parent = i === 0 ? null : i < 7 ? order[0]! : order[recent + Math.floor(random() * (i - recent))]!;
    const node: MindmapNode = {
      id: i === 0 ? 'root' : `n_${hex(random, 12)}`,
      parentId: parent?.id ?? null,
      childIds: [],
      text: i === 0 ? `Übersicht ${words(random, 2)}` : nodeText(random),
      color: random() < 0.15 || (i > 0 && i < 7) ? pick(random, COLORS) : null,
      collapsed: random() < 0.04,
      task: random() < 0.15 ? { checked: random() < 0.5 } : null,
      position: { x: 0, y: 0 },
      size: { width: 100, height: 36 },
      attachments: [],
      paperlessLinks:
        random() < 0.02
          ? [
              {
                documentId: 1 + Math.floor(random() * 5000),
                title: `Beleg ${words(random, 2)}`,
                correspondent: 'Musterfirma',
                documentType: 'Rechnung',
              },
            ]
          : [],
      createdAt: time,
      updatedAt: time,
    };
    if (random() < 0.12) node.note = Array.from({ length: 1 + Math.floor(random() * 4) }, () => words(random, 12)).join('\n');
    parent?.childIds.push(node.id);
    nodes[node.id] = node;
    order.push(node);
  }
  const crossLinks = Array.from({ length: Math.floor(nodeCount / 40) }, () => {
    const from = Math.floor(random() * nodeCount);
    const to = (from + 1 + Math.floor(random() * (nodeCount - 1))) % nodeCount;
    return {
      id: `link_${hex(random, 12)}`,
      fromId: order[from]!.id,
      toId: order[to]!.id,
      label: random() < 0.7 ? words(random, 2) : '',
      color: null,
    };
  });
  return computeLayout({
    formatVersion: 1,
    id,
    title: `${words(random, 2)} ${id}`,
    createdAt: time,
    updatedAt: time,
    revision: 1,
    rootId: 'root',
    layout: { direction: 'balanced', horizontalGap: 72, verticalGap: 20 },
    nodes,
    crossLinks,
  });
}

/** Like a photo: looks like a JPEG at the start and cannot be compressed. */
export function makeImage(random: Random, size: number): Buffer {
  const buffer = Buffer.allocUnsafe(size);
  const numbers = new Uint32Array(Math.ceil(size / 4));
  let state = (Math.floor(random() * 0xffffffff) | 1) >>> 0;
  for (let i = 0; i < numbers.length; i++) {
    state ^= state << 13;
    state ^= state >>> 17;
    state ^= state << 5;
    numbers[i] = state;
  }
  Buffer.from(numbers.buffer).copy(buffer, 0, 0, size);
  buffer.set([0xff, 0xd8, 0xff, 0xe0]);
  return buffer;
}

export function makeSketch(random: Random, size: number): string {
  const strokes: string[] = [];
  let length = 0;
  while (length < size) {
    const points = Array.from({ length: 40 }, () => `${(random() * 800).toFixed(1)},${(random() * 600).toFixed(1)}`);
    const stroke = `<polyline fill="none" stroke="#225" points="${points.join(' ')}"/>`;
    strokes.push(stroke);
    length += stroke.length;
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 600">${strokes.join('')}</svg>`;
}

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

/**
 * Times of a history that is about as full as thinning out (history.ts) ever leaves it, oldest first: one
 * version for the end of every period, 20 from before nodes were deleted, and the newest 10.
 */
export function fullHistory(now: number): Array<{ at: number; beforeRemoval: boolean }> {
  const ends = new Set(
    [[10 * MINUTE, 12], [HOUR, 24], [DAY, 30]].flatMap(([length, count]) =>
      Array.from({ length: count! }, (_, i) => (Math.floor(now / length!) - i) * length!),
    ),
  );
  return [
    ...[...ends].map((end) => ({ at: end - MINUTE, beforeRemoval: false })),
    ...Array.from({ length: 20 }, (_, i) => ({ at: now - (i + 2) * DAY - 5 * HOUR - 11 * MINUTE, beforeRemoval: true })),
    ...Array.from({ length: 10 }, (_, i) => ({ at: now - 2000 - i * 1500, beforeRemoval: false })),
  ].sort((a, b) => a.at - b.at);
}

const toFile = (value: unknown): string => `${JSON.stringify(value, null, 2)}\n`;

function writeMap(dataDir: string, doc: MindmapDocument): void {
  const dir = path.join(dataDir, doc.id);
  fs.mkdirSync(path.join(dir, 'assets'), { recursive: true });
  fs.mkdirSync(path.join(dir, '.history'), { recursive: true });
  fs.writeFileSync(path.join(dir, 'map.json'), toFile(doc));
  fs.writeFileSync(path.join(dir, 'map.md'), generateMarkdown(doc));
}

/** Writes older versions of `doc` and raises its revision accordingly. Every version has another text. */
function writeHistory(
  dataDir: string,
  doc: MindmapDocument,
  times: Array<{ at: number; beforeRemoval: boolean }>,
): MindmapDocument {
  const ids = Object.keys(doc.nodes);
  times.forEach(({ at, beforeRemoval }, i) => {
    const revision = i + 1;
    const changed = ids[1 + (i % (ids.length - 1))]!;
    const version = {
      ...doc,
      revision,
      updatedAt: new Date(at).toISOString(),
      nodes: { ...doc.nodes, [changed]: { ...doc.nodes[changed]!, text: `Stand ${revision}` } },
    };
    const name = `rev-${String(revision).padStart(6, '0')}-${String(at).padStart(13, '0')}-${String(i).padStart(4, '0')}-00aa${beforeRemoval ? '-del' : ''}.json`;
    fs.writeFileSync(path.join(dataDir, doc.id, '.history', name), toFile(version));
  });
  // Saved last of all: thinning out trusts that later versions are also newer
  const current = { ...doc, revision: times.length + 1, updatedAt: new Date(times.at(-1)!.at + 1000).toISOString() };
  fs.writeFileSync(path.join(dataDir, doc.id, 'map.json'), toFile(current));
  return current;
}

/** Puts images into the folder of a map. `shown` ones also appear in its nodes. */
function addImages(dataDir: string, doc: MindmapDocument, random: Random, sizes: number[], name: string): void {
  const nodes = Object.values(doc.nodes);
  sizes.forEach((size, i) => {
    const filename = `${name}-${i + 1}.jpg`;
    fs.writeFileSync(path.join(dataDir, doc.id, 'assets', filename), makeImage(random, size));
    const attachment: NodeAttachment = {
      id: `att_${hex(random, 12)}`,
      type: 'image',
      filename,
      mimeType: 'image/jpeg',
      width: 1600,
      height: 1200,
      createdAt: doc.createdAt,
    };
    nodes[(i * 7 + 1) % nodes.length]!.attachments.push(attachment);
  });
  fs.writeFileSync(path.join(dataDir, doc.id, 'map.json'), toFile(doc));
}

export type StockName = 'klein' | 'mittel' | 'gross';

/** Maps with a fixed number of nodes, in every collection that has the size. */
export const MAP_100 = 'karte-100';
export const MAP_1000 = 'karte-1000';
export const MAP_5000 = 'karte-5000';
/** 1,000 nodes, 20 images with 200 kB and one with 3 MB. */
export const MAP_IMAGES = 'karte-bilder';
export const IMAGES_IN_MAP = 20;
export const SMALL_IMAGE = 200_000;
export const LARGE_IMAGE = 3_000_000;
/** The server takes nothing larger. */
export const LARGEST_IMAGE = 15 * 1024 * 1024;

/** id and number of nodes */
function plan(stock: StockName, random: Random): Array<[string, number]> {
  const between = (from: number, to: number) => from + Math.floor(random() * (to - from + 1));
  const rest = (count: number, nodes: () => number): Array<[string, number]> =>
    Array.from({ length: count }, (_, i) => [`karte-${String(i + 1).padStart(3, '0')}-x`, nodes()]);
  if (stock === 'klein') return rest(10, () => between(40, 60));
  if (stock === 'mittel') {
    return [[MAP_100, 100], [MAP_1000, 1000], ...rest(98, () => (random() < 0.15 ? between(200, 1000) : between(20, 150)))];
  }
  return [
    [MAP_100, 100],
    [MAP_1000, 1000],
    [MAP_5000, 5000],
    ['karte-5000-b', 5000],
    [MAP_IMAGES, 1000],
    ...rest(495, () => (random() < 0.08 ? between(200, 1000) : between(20, 150))),
  ];
}

export interface StockInfo {
  maps: number;
  nodes: number;
  mapsMb: number;
  historyFiles: number;
  historyMb: number;
  images: number;
  imagesMb: number;
}

/** Fills an empty folder. Maps with a full history: MAP_100, MAP_1000 and MAP_5000 of the large collection. */
export function writeStock(dataDir: string, stock: StockName, now = Date.now()): void {
  const random = seeded(stock === 'klein' ? 1 : stock === 'mittel' ? 2 : 3);
  const entries = plan(stock, random);
  fs.mkdirSync(path.join(dataDir, '.trash'), { recursive: true });
  const full = fullHistory(now);
  const some = Array.from({ length: 10 }, (_, i) => ({ at: now - (10 - i) * DAY - HOUR, beforeRemoval: false }));

  entries.forEach(([id, nodeCount], i) => {
    let doc = makeMap(random, id, nodeCount, now - 40 * DAY - i * MINUTE);
    if (i % Math.floor(entries.length / RARE_COUNT) === 1 && i / Math.floor(entries.length / RARE_COUNT) < RARE_COUNT) {
      Object.values(doc.nodes)[5]!.text = `Der Quastenflosser ${i}`;
    }
    writeMap(dataDir, doc);
    if (stock !== 'gross') return;
    if (id === MAP_100 || id === MAP_1000 || id === MAP_5000) doc = writeHistory(dataDir, doc, full);
    else if (i % 5 === 0) doc = writeHistory(dataDir, doc, some);
    // About 50 MB of images in all
    if (id === MAP_IMAGES) {
      addImages(dataDir, doc, random, [...Array<number>(IMAGES_IN_MAP).fill(SMALL_IMAGE), LARGE_IMAGE], 'bild');
    } else if (id.endsWith('-x') && i % 10 === 3) {
      addImages(dataDir, doc, random, [SMALL_IMAGE, 250_000, 400_000], 'foto');
    }
  });
}

/** More images for a backup of about 200 MB. They are in the folders only, no map shows them. */
export function addMoreImages(dataDir: string, megabytes: number): void {
  const random = seeded(4);
  const size = 2_000_000;
  for (let i = 0; i < Math.round((megabytes * 1e6) / size); i++) {
    const id = `karte-${String((i % 50) + 1).padStart(3, '0')}-x`;
    fs.writeFileSync(path.join(dataDir, id, 'assets', `zusatz-${i + 1}.jpg`), makeImage(random, size));
  }
}

export function describeStock(dataDir: string): StockInfo {
  const info = { maps: 0, nodes: 0, mapsMb: 0, historyFiles: 0, historyMb: 0, images: 0, imagesMb: 0 };
  const size = (file: string) => fs.statSync(file).size / 1e6;
  for (const id of fs.readdirSync(dataDir)) {
    const dir = path.join(dataDir, id);
    if (id.startsWith('.') || !fs.existsSync(path.join(dir, 'map.json'))) continue;
    info.maps += 1;
    info.nodes += Object.keys((JSON.parse(fs.readFileSync(path.join(dir, 'map.json'), 'utf8')) as MindmapDocument).nodes).length;
    info.mapsMb += size(path.join(dir, 'map.json'));
    for (const file of fs.readdirSync(path.join(dir, '.history'))) {
      info.historyFiles += 1;
      info.historyMb += size(path.join(dir, '.history', file));
    }
    for (const file of fs.readdirSync(path.join(dir, 'assets'))) {
      info.images += 1;
      info.imagesMb += size(path.join(dir, 'assets', file));
    }
  }
  for (const key of ['mapsMb', 'historyMb', 'imagesMb'] as const) info[key] = Math.round(info[key] * 10) / 10;
  return info;
}
