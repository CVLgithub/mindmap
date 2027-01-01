import { randomBytes } from 'node:crypto';
import * as fs from 'node:fs/promises';
import * as path from 'node:path';
import type { Readable } from 'node:stream';
import {
  assertNotTooDeep,
  computeLayout,
  createMindmap,
  generateId,
  generateMarkdown,
  isValidId,
  slugifyTitle,
  summarizeDocument,
  validateDocument,
  withWholeCharacters,
  withWholeCharactersInside,
  type DocumentSummary,
  type MindmapDocument,
  type NodeAttachment,
} from '@mindmap/core';
import {
  AlreadyExistsError,
  ConflictError,
  InvalidIdError,
  NotFoundError,
  TooLargeForHeapError,
  ValidationError,
} from './errors.js';
import {
  StagedFile,
  copyFileSynced,
  isAbandoned,
  isTemporaryName,
  linkFile,
  makeFolder,
  removeAbandoned,
  syncFolder,
  writeFileAtomic,
  writeFilesAtomic,
} from './atomicFile.js';
import { FileCache, fileKey, inParallel, isSettled, keyOfFile, readWithKey, type FileContent } from './fileCache.js';
import { HeapRoom, heapNeededFor, heapNeededForFile } from './heapRoom.js';
import { newestFirst, parseVersionId, versionIdFor, versionsToDelete } from './history.js';
import { HistoryList, type HistoryVersionInfo, type NewerVersion } from './historyList.js';
import { inPieces, type ZipEntry } from './zip.js';

export const MAX_ASSET_BYTES = 15 * 1024 * 1024; // 15 MiB
export const ASSET_TOO_LARGE_MESSAGE = 'Die Datei ist größer als 15 MB.';

/** Large enough for most images in one or two reads, small enough for many at the same time. */
const ASSET_CHUNK_BYTES = 256 * 1024;

const PARALLEL_STATS = 16;
/** Happens in the background, others come first. */
const PARALLEL_CLEANING = 2;
/** Somebody would have to change the file again in exactly the moment we save, this many times. */
const REPLACE_ATTEMPTS = 10;

const TRASH_DIR_NAME = '.trash';
const TRASH_META_FILE = '.trash-meta.json';
const HISTORY_DIR_NAME = '.history';
const ASSETS_DIR_NAME = 'assets';
const MAP_JSON_FILE = 'map.json';
const MAP_MD_FILE = 'map.md';
/** Where a new map is put together. Has a dot, so it can never be the folder of a map. */
const NEW_MAP_DIR = /^\.new-[0-9a-f]{12}$/;
/** Has a dot, so it can never be the folder of a map. */
const PINS_FILE = 'pins.json';

const SAFE_ASSET_FILENAME_PATTERN = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$/;

const MIME_TO_EXT: ReadonlyMap<string, string> = new Map([
  ['image/png', '.png'],
  ['image/jpeg', '.jpg'],
  ['image/webp', '.webp'],
  ['image/gif', '.gif'],
  ['image/svg+xml', '.svg'],
]);

const EXT_TO_MIME: Record<string, string> = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
  '.svg': 'image/svg+xml',
};

const normalizeMime = (mimeType: string): string => mimeType.split(';')[0]!.trim().toLowerCase();

export interface MapSummary extends DocumentSummary {
  pinned: boolean;
}

export interface TrashItem {
  id: string;
  originalId: string;
  title: string;
  deletedAt: string;
  revision: number;
  nodeCount: number;
}

export interface CreateMapInput {
  id?: string;
  title?: string;
  map?: unknown;
}

export interface RestoreTrashResult {
  map: MindmapDocument;
  restoredFrom: string;
  renamed: boolean;
}

export interface AssetDescription {
  filename?: string;
  mimeType: string;
  type: 'image' | 'sketch';
  width?: number;
  height?: number;
  alt?: string;
}

export interface SaveAssetInput extends AssetDescription {
  buffer: Uint8Array;
}

/** What of an upload was kept. Nothing if it will be refused anyway. */
interface ReceivedAsset {
  size: number;
  content: Uint8Array | StagedFile | null;
}

export interface SaveAssetResult {
  attachment: NodeAttachment;
  url: string;
}

export interface LoadedMap {
  doc: MindmapDocument;
  key: string | null;
}

export interface OpenAsset {
  /** Closes the file when it has ended or is destroyed. */
  stream: Readable;
  size: number;
  mimeType: string;
  /** Says whether the file is still the same later on, null if that cannot be told. */
  key: string | null;
}

export interface UpdateAssetResult {
  filename: string;
  mimeType: string;
  size: number;
  url: string;
}

/** File names of all images and sketches a version of a map shows. */
function referencedAssets(doc: MindmapDocument): Set<string> {
  return new Set(
    Object.values(doc.nodes).flatMap((node) => node.attachments.map((att) => att.filename)),
  );
}

/** What is not there is null, every other error stays one. */
function unlessMissing(err: unknown): null {
  if ((err as NodeJS.ErrnoException).code === 'ENOENT') return null;
  throw err;
}

/** Null if there is no such file, or something else with this name. */
async function readIfFile(filePath: string): Promise<Buffer | null> {
  const handle = await fs.open(filePath, 'r').catch(unlessMissing);
  if (!handle) return null;
  try {
    return (await handle.stat()).isFile() ? await handle.readFile() : null;
  } finally {
    await handle.close();
  }
}

/** Always the same buffer, otherwise reading many images leaves a lot of garbage. */
async function* piecesOf(handle: fs.FileHandle): AsyncGenerator<Uint8Array> {
  const buffer = Buffer.allocUnsafe(ASSET_CHUNK_BYTES);
  for (;;) {
    const { bytesRead } = await handle.read(buffer, 0, buffer.length, null);
    if (bytesRead === 0) return;
    yield buffer.subarray(0, bytesRead);
  }
}

async function pathExists(target: string): Promise<boolean> {
  try {
    await fs.access(target);
    return true;
  } catch {
    return false;
  }
}

function assertValidEntityId(id: string, label = 'id'): void {
  if (!isValidId(id)) {
    throw new InvalidIdError(
      `Invalid ${label} "${id}". Allowed pattern: ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$.`,
    );
  }
}

function assertValidAssetFilename(filename: string): void {
  if (
    typeof filename !== 'string' ||
    !SAFE_ASSET_FILENAME_PATTERN.test(filename) ||
    filename.includes('..') ||
    filename.includes('/') ||
    filename.includes('\\')
  ) {
    throw new InvalidIdError(
      `Invalid asset filename "${filename}". Allowed pattern: ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$.`,
    );
  }
}

function assertWithinDir(baseDir: string, resolvedTarget: string): void {
  const normalizedBase = path.resolve(baseDir);
  const normalizedTarget = path.resolve(resolvedTarget);
  if (
    normalizedTarget !== normalizedBase &&
    !normalizedTarget.startsWith(normalizedBase + path.sep)
  ) {
    throw new InvalidIdError('Path traversal detected.');
  }
}

function formatJson(value: unknown): string {
  return `${JSON.stringify(value, null, 2)}\n`;
}

function mapNotFound(err: unknown): never {
  if ((err as NodeJS.ErrnoException).code === 'ENOENT') throw new NotFoundError('Map not found.');
  throw err;
}

/** May also be half of a whole one, or text that looks like that. */
const HALF_CHARACTER_IN_JSON = /\\u[dD][89a-fA-F]/;

function parseMap(raw: Buffer, filePath: string): MindmapDocument {
  let parsed: unknown;
  const json = raw.toString('utf8');
  try {
    parsed = JSON.parse(json);
  } catch {
    throw new ValidationError(`Corrupted JSON in "${path.basename(filePath)}".`);
  }
  const validation = validateDocument(parsed);
  if (!validation.valid) {
    throw new ValidationError('Stored map failed validation.', validation.errors);
  }
  // From before they were replaced when saving. There is no other way to write them into a file
  return (HALF_CHARACTER_IN_JSON.test(json) ? withWholeCharactersInside(parsed) : parsed) as MindmapDocument;
}

/**
 * A map has the name of its folder (FORMAT.md § 1). A folder somebody has copied or renamed still says
 * something else inside, until the next save.
 */
const named = (doc: MindmapDocument, id: string): MindmapDocument => (doc.id === id ? doc : { ...doc, id });

/** In the order in which they have to be replaced: the second one only shows what is in the first. */
const mapFiles = (mapDir: string, doc: MindmapDocument): Array<[string, string]> => [
  [path.join(mapDir, MAP_JSON_FILE), formatJson(doc)],
  [path.join(mapDir, MAP_MD_FILE), generateMarkdown(doc)],
];

/** Where the root element of an XML document begins: after its declaration, comments and the doctype. */
function startOfRoot(xml: string): number {
  let at = 0;
  for (;;) {
    while (/\s/.test(xml.charAt(at))) at += 1;
    let end: number;
    if (xml.startsWith('<?', at)) end = xml.indexOf('?>', at) + 2;
    else if (xml.startsWith('<!--', at)) end = xml.indexOf('-->', at + 4) + 3;
    else if (/^<!doctype/i.test(xml.slice(at, at + 9))) {
      end = xml.indexOf('>', at) + 1;
      // Some programs define names in there, in brackets
      const bracket = xml.indexOf('[', at);
      if (bracket !== -1 && bracket < end) end = xml.indexOf('>', xml.indexOf(']', bracket)) + 1;
    } else return at;
    if (end <= at) return at;
    at = end;
  }
}

function assertValidSvgBuffer(buffer: Uint8Array): void {
  // Leaves out the mark that some programs put at the beginning
  const text = new TextDecoder().decode(buffer);
  const start = startOfRoot(text);
  if (!/^<(?:[\w.-]+:)?svg[\s/>]/.test(text.slice(start, start + 100))) {
    throw new ValidationError('This is no SVG image.', [], 'not_svg');
  }
}

const UMLAUTS: Record<string, string> = { ä: 'ae', ö: 'oe', ü: 'ue', Ä: 'Ae', Ö: 'Oe', Ü: 'Ue', ß: 'ss' };

/** A name for the file as close as possible to what the user has called it, null if nothing of that can be used. */
function toAssetFilename(rawFilename: string, requiredExt: string): string | null {
  const name = rawFilename.trim();
  // No browser sends a path, so somebody is up to something
  if (/[/\\]/.test(name)) {
    throw new ValidationError(`Invalid asset filename "${rawFilename}".`, [], 'invalid_filename');
  }
  const stem = path
    .basename(name, path.extname(name))
    // macOS writes umlauts as two characters
    .normalize('NFC')
    .replace(/[äöüÄÖÜß]/g, (letter) => UMLAUTS[letter]!)
    .normalize('NFKD')
    .replace(/\p{M}/gu, '')
    .replace(/[^a-zA-Z0-9._-]+/g, '-')
    // „…“ has become three of them
    .replace(/\.{2,}/g, '.')
    .replace(/^[^a-zA-Z0-9]+/, '')
    .slice(0, 96)
    .replace(/[.-]+$/, '');
  return stem ? `${stem}${requiredExt}` : null;
}

/** Removes a folder for which `isFreePlace` is true. Fails if something else is in it after all. */
async function removeEmptyPlace(mapDir: string): Promise<void> {
  for (const dir of [path.join(mapDir, ASSETS_DIR_NAME), path.join(mapDir, HISTORY_DIR_NAME), mapDir]) {
    const names = await fs.readdir(dir).catch(unlessMissing);
    if (!names) continue;
    for (const name of names.filter(isTemporaryName)) await fs.unlink(path.join(dir, name));
    await fs.rmdir(dir);
  }
}

export class FileSystemStorage {
  readonly dataDir: string;
  readonly trashDir: string;
  private readonly locks = new Map<string, Promise<unknown>>();
  private snapshotCounter = 0;
  /** What the list shows, by folder. Never whole maps, they would need far too much memory. */
  private readonly summaries = new FileCache<DocumentSummary>();
  private readonly historyList = new HistoryList(async (filePath) => {
    const { raw, key } = await readWithKey(filePath);
    try {
      return { key, doc: parseMap(raw, filePath) };
    } catch {
      return { key, doc: null };
    }
  });

  constructor(
    dataDir: string,
    private readonly room: HeapRoom = new HeapRoom(),
  ) {
    this.dataDir = path.resolve(dataDir);
    this.trashDir = path.join(this.dataDir, TRASH_DIR_NAME);
  }

  async init(): Promise<void> {
    await makeFolder(this.dataDir);
    await makeFolder(this.trashDir);
  }

  /**
   * Removes the temporary files and unfinished maps a crash has left, in all places where this class writes, also
   * in the trash. Returns how many. Ends early once `isStopped` says so.
   */
  async removeAbandonedFiles(isStopped: () => boolean = () => false): Promise<number> {
    let count = 0;
    const clearMaps = async (dir: string): Promise<void> => {
      const { removed, others } = await removeAbandoned(dir);
      count += removed;
      // No links, they are no directories here
      const mapDirs = others.filter((entry) => entry.isDirectory() && isValidId(entry.name));
      await inParallel(mapDirs, PARALLEL_CLEANING, async ({ name }) => {
        if (isStopped()) return;
        const mapDir = path.join(dir, name);
        const inMap = await removeAbandoned(mapDir);
        count += inMap.removed;
        for (const { name: folder } of inMap.others.filter((entry) => entry.isDirectory())) {
          if (folder !== ASSETS_DIR_NAME && folder !== HISTORY_DIR_NAME) continue;
          count += (await removeAbandoned(path.join(mapDir, folder))).removed;
        }
      });
    };
    await clearMaps(this.dataDir);
    // Maps that were never finished, so nobody was told that they exist
    for (const entry of await fs.readdir(this.dataDir, { withFileTypes: true }).catch(() => [])) {
      const unfinished = path.join(this.dataDir, entry.name);
      if (isStopped() || !entry.isDirectory() || !NEW_MAP_DIR.test(entry.name)) continue;
      const stat = await fs.lstat(unfinished).catch(() => null);
      if (!stat?.isDirectory() || !isAbandoned(stat)) continue;
      await fs.rm(unfinished, { recursive: true }).then(() => (count += 1), () => {});
    }
    if ((await fs.lstat(this.trashDir).catch(() => null))?.isDirectory()) {
      await clearMaps(this.trashDir);
      // What is left of a map if the server crashes while it is deleted for good
      for (const entry of await fs.readdir(this.trashDir, { withFileTypes: true }).catch(() => [])) {
        const mapDir = path.join(this.trashDir, entry.name);
        if (isStopped() || !entry.isDirectory() || !isValidId(entry.name)) continue;
        if (await this.isFreePlace(mapDir).catch(() => false)) await removeEmptyPlace(mapDir).then(() => (count += 1), () => {});
      }
    }
    return count;
  }

  private withLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
    const previous = this.locks.get(key) ?? Promise.resolve();
    const run = previous.then(fn, fn);
    const cleanup = run.then(
      () => {
        if (this.locks.get(key) === cleanup) {
          this.locks.delete(key);
        }
      },
      () => {
        if (this.locks.get(key) === cleanup) {
          this.locks.delete(key);
        }
      },
    );
    this.locks.set(key, cleanup);
    return run;
  }

  /**
   * Everything that changes the folder of a map, or something in it. Within `trash:`, never the other way round.
   * Only for short work: whatever arrives or is large is written before, next to where it belongs.
   */
  private withMapLock<T>(id: string, fn: () => Promise<T>): Promise<T> {
    return this.withLock(`map:${id}`, fn);
  }

  /**
   * Runs `fn` with the lock of an id no map has: `base`, or else with a number. A new map (`isNew`) also
   * leaves out the ids of maps in the trash: a device may still have changes for one of them, and they
   * would end up in the new map.
   */
  private async withFreeMapId<T>(base: string, isNew: boolean, fn: (id: string) => Promise<T>): Promise<T> {
    for (;;) {
      const trashed = isNew ? await this.trashedMapIds(base) : new Set<string>();
      const id = await this.pickUniqueMapId(base, trashed);
      const done = await this.withMapLock(id, async () => {
        // Somebody may have taken it while this was waiting
        const isTaken = !(await this.isFreePlace(this.resolveMapDir(id))) || (isNew && (await this.trashedMapIds(id)).has(id));
        return isTaken ? null : { result: await fn(id) };
      });
      if (done) return done.result;
    }
  }

  /** Ids of maps in the trash, at least those that begin with `base`. */
  private async trashedMapIds(base: string): Promise<Set<string>> {
    const ids = new Set<string>();
    for (const name of await fs.readdir(this.trashDir)) {
      // The folder begins with the id of the map, see pickUniqueTrashId
      if (!name.startsWith(base)) continue;
      ids.add(name);
      try {
        const meta = JSON.parse(await fs.readFile(path.join(this.trashDir, name, TRASH_META_FILE), 'utf8')) as Partial<TrashItem>;
        if (typeof meta.originalId === 'string') ids.add(meta.originalId);
      } catch {
        // Without the details the name of the folder has to do
      }
    }
    return ids;
  }

  private resolveMapDir(id: string): string {
    assertValidEntityId(id, 'map id');
    const target = path.resolve(this.dataDir, id);
    assertWithinDir(this.dataDir, target);
    return target;
  }

  private resolveTrashDir(trashId: string): string {
    assertValidEntityId(trashId, 'trash id');
    const target = path.resolve(this.trashDir, trashId);
    assertWithinDir(this.trashDir, target);
    return target;
  }

  private resolveHistoryFile(mapDir: string, versionId: string): string {
    assertValidEntityId(versionId, 'version id');
    const historyDir = path.join(mapDir, HISTORY_DIR_NAME);
    const target = path.resolve(historyDir, `${versionId}.json`);
    assertWithinDir(historyDir, target);
    return target;
  }

  private resolveAssetFile(mapDir: string, filename: string): string {
    assertValidAssetFilename(filename);
    const assetsDir = path.join(mapDir, ASSETS_DIR_NAME);
    const target = path.resolve(assetsDir, filename);
    assertWithinDir(assetsDir, target);
    return target;
  }

  private async readMapJson(filePath: string): Promise<MindmapDocument> {
    const raw = await fs.readFile(filePath).catch(mapNotFound);
    return parseMap(raw, filePath);
  }

  /** What it takes to read this map. Zero if it is small or not there. */
  async heapNeededForMap(id: string): Promise<number> {
    return this.heapNeededIn(path.join(this.dataDir, id));
  }

  async heapNeededForTrashed(trashId: string): Promise<number> {
    return this.heapNeededIn(path.join(this.trashDir, trashId));
  }

  private async heapNeededIn(mapDir: string): Promise<number> {
    const stat = isValidId(path.basename(mapDir)) && (await fs.stat(path.join(mapDir, MAP_JSON_FILE)).catch(() => null));
    return stat ? heapNeededForFile(stat.size) : 0;
  }

  /** For reading a map just to take something out of it. Call the answer afterwards. */
  async enterToRead(id: string): Promise<() => void> {
    return this.room.enter(await this.heapNeededForMap(id));
  }

  /** The key says whether the file is still the same later on, null if that cannot be told. */
  async loadMap(id: string): Promise<LoadedMap> {
    return (await this.loadMapUnless(id, () => false))!;
  }

  /** Null if `isKnown` says yes to the key of the file. Then it is not read at all. */
  async loadMapUnless(id: string, isKnown: (key: string) => boolean): Promise<LoadedMap | null> {
    const filePath = path.join(this.resolveMapDir(id), MAP_JSON_FILE);
    const reading = this.summaries.startReading(id);
    try {
      const { raw, key } = await readWithKey(filePath, { isKnown }).catch(mapNotFound);
      if (raw === null) return null;
      const doc = named(parseMap(raw, filePath), id);
      reading.store(key, summarizeDocument(doc));
      return { doc, key };
    } finally {
      reading.end();
    }
  }

  /** Every folder with a `map.json` and the key of this file, without reading it. */
  async mapKeys(): Promise<Map<string, string>> {
    const entries = await fs.readdir(this.dataDir, { withFileTypes: true });
    const ids = entries
      .filter((entry) => entry.isDirectory() && !entry.name.startsWith('.') && isValidId(entry.name))
      .map((entry) => entry.name);
    const keys = new Map<string, string>();
    const found = await inParallel(ids, PARALLEL_STATS, (id) => keyOfFile(path.join(this.dataDir, id, MAP_JSON_FILE)));
    found.forEach((key, i) => key && keys.set(ids[i]!, key));
    return keys;
  }

  /** For everything that only needs to know whether there is such a map. */
  private async requireMap(mapDir: string): Promise<void> {
    if (!(await pathExists(path.join(mapDir, MAP_JSON_FILE)))) throw new NotFoundError('Map not found.');
  }

  /**
   * While a map is being replaced, the version before is the same file under a second name. After a crash at
   * that moment it stays like this until the next save, and an editor that writes into the one changes both.
   */
  async separateVersions(isStopped: () => boolean = () => false): Promise<void> {
    for (const entry of await fs.readdir(this.dataDir, { withFileTypes: true })) {
      if (isStopped()) return;
      if (!entry.isDirectory() || !isValidId(entry.name)) continue;
      const mapDir = this.resolveMapDir(entry.name);
      const mapFile = path.join(mapDir, MAP_JSON_FILE);
      const hasTwoNames = async () => ((await fs.stat(mapFile).catch(unlessMissing))?.nlink ?? 1) > 1;
      if (!(await hasTwoNames())) continue;
      await this.withMapLock(entry.name, async () => {
        if (!(await hasTwoNames())) return;
        const { ino, dev } = await fs.stat(mapFile);
        const historyDir = path.join(mapDir, HISTORY_DIR_NAME);
        for (const name of (await fs.readdir(historyDir).catch(unlessMissing)) ?? []) {
          const version = path.join(historyDir, name);
          const stat = await fs.lstat(version);
          if (stat.ino === ino && stat.dev === dev) await writeFileAtomic(version, await fs.readFile(version));
        }
      });
    }
  }

  /**
   * Whether a map can have this folder: there is none, or only what a crash has left of creating one. Earlier
   * versions of this server made the empty folders first. Anything else in there belongs to somebody.
   */
  private async isFreePlace(mapDir: string): Promise<boolean> {
    const stat = await fs.lstat(mapDir).catch(unlessMissing);
    if (!stat) return true;
    if (!stat.isDirectory()) return false;
    const ours = [mapDir, path.join(mapDir, ASSETS_DIR_NAME), path.join(mapDir, HISTORY_DIR_NAME)];
    for (const dir of ours) {
      const entries = await fs.readdir(dir, { withFileTypes: true }).catch((err: NodeJS.ErrnoException) => {
        if (err.code === 'ENOENT') return [];
        return null;
      });
      const isEmpty = entries?.every(
        (entry) =>
          (entry.isFile() && isTemporaryName(entry.name)) ||
          (dir === mapDir && entry.isDirectory() && ours.includes(path.join(mapDir, entry.name))),
      );
      if (!isEmpty) return false;
    }
    return true;
  }

  /**
   * Puts a finished folder in its place, all at once. Call with the lock of the map. Fails if something has
   * appeared there since `isFreePlace`, it is never overwritten: only empty folders are removed.
   */
  private async putInPlace(finishedDir: string, mapDir: string): Promise<void> {
    await removeEmptyPlace(mapDir);
    await fs.rename(finishedDir, mapDir);
    this.summaries.drop(path.basename(mapDir));
  }

  /** For a map that is not replaced but new in this place. The caller has to sync `dataDir` afterwards. */
  private async writeMapFiles(mapDir: string, doc: MindmapDocument): Promise<void> {
    // Writing the files syncs the folder they are all in
    await fs.mkdir(path.join(mapDir, ASSETS_DIR_NAME), { recursive: true });
    await fs.mkdir(path.join(mapDir, HISTORY_DIR_NAME), { recursive: true });
    this.summaries.drop(path.basename(mapDir));
    await writeFilesAtomic(mapFiles(mapDir, doc));
  }

  private async pickUniqueMapId(baseSlug: string, trashed: ReadonlySet<string>): Promise<string> {
    const base = isValidId(baseSlug) ? baseSlug : 'mindmap';
    const isFree = async (id: string) => !trashed.has(id) && (await this.isFreePlace(path.join(this.dataDir, id)));
    if (await isFree(base)) return base;

    for (let i = 2; i < 10000; i++) {
      const candidate = `${base}-${i}`;
      if (isValidId(candidate) && (await isFree(candidate))) return candidate;
    }

    const fallback = `${base.slice(0, 100)}-${randomBytes(4).toString('hex')}`;
    return fallback;
  }

  private async pickUniqueTrashId(originalId: string): Promise<string> {
    if (!(await pathExists(path.join(this.trashDir, originalId)))) {
      return originalId;
    }
    const stamp = Date.now().toString(36);
    for (let i = 0; i < 1000; i++) {
      const suffix = i === 0 ? stamp : `${stamp}-${i}`;
      const candidate = `${originalId.slice(0, 100)}-${suffix}`;
      if (isValidId(candidate) && !(await pathExists(path.join(this.trashDir, candidate)))) {
        return candidate;
      }
    }
    return `${originalId.slice(0, 100)}-${randomBytes(4).toString('hex')}`;
  }

  private async pickUniqueAssetFilename(
    assetsDir: string,
    preferred: string | undefined,
    prefix: 'img' | 'sketch',
    ext: string,
  ): Promise<string> {
    const sanitized = preferred === undefined ? null : toAssetFilename(preferred, ext);
    if (sanitized !== null) {
      if (!(await pathExists(path.join(assetsDir, sanitized)))) {
        return sanitized;
      }
      const stem = sanitized.slice(0, -ext.length).slice(0, 88);
      for (let i = 2; i < 1000; i++) {
        const candidate = `${stem}-${i}${ext}`;
        if (
          SAFE_ASSET_FILENAME_PATTERN.test(candidate) &&
          !(await pathExists(path.join(assetsDir, candidate)))
        ) {
          return candidate;
        }
      }
    }

    const stamp = Date.now().toString(36);
    const rand = randomBytes(4).toString('hex');
    return `${prefix}-${stamp}-${rand}${ext}`;
  }

  /**
   * Replaces a map by what `next` makes of it and keeps the version before in `.history/`. Whenever this is
   * interrupted, the map is completely the old or completely the new one, and the old one is not lost. Only
   * call with the lock of the map. `next` may throw, and it is asked again if somebody else changes the file
   * at the same time.
   */
  private async replaceMap(
    id: string,
    next: (current: MindmapDocument) => MindmapDocument | Promise<MindmapDocument>,
  ): Promise<MindmapDocument> {
    const mapDir = this.resolveMapDir(id);
    for (let attempt = 1; attempt <= REPLACE_ATTEMPTS; attempt++) {
      // Synced because it may have been written from outside, and its history entry has to last
      const before = await readWithKey(path.join(mapDir, MAP_JSON_FILE), { sync: true }).catch(mapNotFound);
      const current = named(parseMap(before.raw, MAP_JSON_FILE), id);
      const doc = await next(current);
      if (await this.tryReplaceMap(mapDir, before, current, doc)) return doc;
    }
    throw new Error(`Map "${id}" keeps being changed from outside.`);
  }

  /** Returns false if the file is no longer what was read. Then nothing has changed. */
  private async tryReplaceMap(
    mapDir: string,
    before: FileContent,
    current: MindmapDocument,
    doc: MindmapDocument,
  ): Promise<boolean> {
    const mapFile = path.join(mapDir, MAP_JSON_FILE);
    const historyDir = path.join(mapDir, HISTORY_DIR_NAME);
    await makeFolder(path.join(mapDir, ASSETS_DIR_NAME));
    await makeFolder(historyDir);

    this.snapshotCounter = (this.snapshotCounter + 1) % 10000;
    const versionId = versionIdFor(current, doc, this.snapshotCounter, randomBytes(2).toString('hex'));
    const versionFile = path.join(historyDir, `${versionId}.json`);
    /** Not ctime, a second name for the file changes it. */
    const isUnchanged = async (file: string): Promise<boolean> => {
      const stat = await fs.stat(file, { bigint: true }).catch(() => null);
      return stat !== null && (['dev', 'ino', 'size', 'mtimeNs'] as const).every((key) => stat[key] === before.stat[key]);
    };

    let isReplaced = false;
    let mayBeReplaced = false;
    let versionSaved: Promise<void> | undefined;
    try {
      // The old version is already on disk, and the map is never written in place: a second name is enough
      let isLinked = await linkFile(mapFile, versionFile);
      if (isLinked && !(await isUnchanged(versionFile))) {
        if (!(await isUnchanged(mapFile))) return false;
        // Some network drives give every name its own number, so this link may be to anything. What was read is certain
        await fs.unlink(versionFile);
        isLinked = false;
      }
      // Takes its time, like writing the new files, so both at once
      versionSaved = isLinked ? syncFolder(historyDir) : writeFileAtomic(versionFile, before.raw);
      versionSaved.catch(() => {});
      isReplaced = await writeFilesAtomic(mapFiles(mapDir, doc), async () => {
        await versionSaved;
        this.summaries.drop(path.basename(mapDir));
        mayBeReplaced = await isUnchanged(mapFile);
        return mayBeReplaced;
      });
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'ENOENT' && !(await pathExists(mapFile))) return false;
      // An error after the new map is in its place: the old one is only in the history now
      isReplaced = mayBeReplaced && !(await isUnchanged(mapFile));
      throw error;
    } finally {
      // Two names for one file must not stay, somebody may edit the map in place
      if (!isReplaced) {
        // If writing the map fails first, the version would otherwise appear after this
        await versionSaved?.catch(() => {});
        await fs.unlink(versionFile).catch(() => {});
      }
    }
    if (isReplaced) {
      // The map is saved. Versions that are too many now can also go next time
      await this.pruneHistory(historyDir, versionId).catch(() => {});
    }
    return isReplaced;
  }

  private async pruneHistory(historyDir: string, created: string): Promise<void> {
    const versions = (await fs.readdir(historyDir))
      .filter((name) => name.endsWith('.json') && !name.startsWith('.'))
      .map((name) => parseVersionId(name.slice(0, -'.json'.length)))
      .filter((version) => version !== null);
    for (const id of versionsToDelete(versions, Date.now(), created)) {
      await fs.unlink(path.join(historyDir, `${id}.json`)).catch(() => {});
    }
  }

  /** Reads only maps that have changed since the last time. */
  async listMaps(): Promise<MapSummary[]> {
    await this.init();
    const keys = await this.mapKeys();
    this.summaries.keepOnly(keys);
    const pinned = new Set(await this.knownPins());
    const summaries: MapSummary[] = [];

    for (const [id, key] of keys) {
      try {
        const summary = this.summaries.get(id, key) ?? (await this.readSummary(id));
        summaries.push({ ...summary, branchColors: [...summary.branchColors], pinned: pinned.has(id) });
      } catch {
        // Ignore unreadable or corrupted directories when listing
      }
    }

    summaries.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
    return summaries;
  }

  private async readSummary(id: string): Promise<DocumentSummary> {
    const leave = await this.enterToRead(id);
    try {
      return summarizeDocument((await this.loadMap(id)).doc);
    } finally {
      leave();
    }
  }

  // ---------- Pinned maps (FORMAT.md §1.1) ----------

  /** A missing or damaged file means that nothing is pinned. Fails if the file cannot be read at all. */
  private async readPins(): Promise<string[]> {
    let raw: string;
    try {
      raw = await fs.readFile(path.join(this.dataDir, PINS_FILE), 'utf8');
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code === 'ENOENT') return [];
      throw err;
    }
    try {
      const { pinned } = JSON.parse(raw) as { pinned?: unknown };
      if (!Array.isArray(pinned)) return [];
      return [...new Set(pinned.filter((id): id is string => typeof id === 'string' && isValidId(id)))];
    } catch {
      return [];
    }
  }

  private async knownPins(): Promise<string[]> {
    try {
      return await this.readPins();
    } catch {
      return [];
    }
  }

  /** Changes nothing about the map itself: neither its revision nor the time of its last change. */
  async setPinned(id: string, pinned: boolean): Promise<void> {
    const isMap = (mapId: string) => pathExists(path.join(this.resolveMapDir(mapId), MAP_JSON_FILE));
    if (!(await isMap(id))) throw new NotFoundError('Map not found.');
    await this.withLock('pins', async () => {
      const before = await this.readPins();
      if (before.includes(id) === pinned) return;
      const next = pinned ? [...before, id] : before.filter((other) => other !== id);
      // Forgets maps whose folder somebody has removed
      const exists = await Promise.all(next.map(isMap));
      const content = { formatVersion: 1, pinned: next.filter((_, i) => exists[i]) };
      await writeFileAtomic(path.join(this.dataDir, PINS_FILE), formatJson(content));
    });
  }

  async createMap(input: CreateMapInput = {}): Promise<MindmapDocument> {
    await this.init();

    const { id, title, map } = input;
    if (title !== undefined && title !== null && typeof title !== 'string') {
      throw new ValidationError('title must be a string.');
    }
    if (map !== undefined) {
      const validation = validateDocument(map);
      if (!validation.valid) throw new ValidationError('Invalid map payload.', validation.errors);
      assertNotTooDeep(map as MindmapDocument);
    }
    // Before a lot is copied for nothing
    const isTaken = async () => !(await this.isFreePlace(this.resolveMapDir(id!)));
    const taken = () => new AlreadyExistsError(`Map "${id}" already exists.`);
    if (id !== undefined && (await isTaken())) throw taken();

    // Nobody sees the map before it is complete, and a crash leaves nothing with its name
    const newDir = path.join(this.dataDir, `.new-${randomBytes(6).toString('hex')}`);
    await fs.mkdir(newDir);
    try {
      if (map !== undefined) await this.copyAssets(map as MindmapDocument, newDir);
      if (id === undefined) {
        return await this.withFreeMapId(slugifyTitle(title ?? 'neue-mindmap'), true, (free) => this.createMapAt(free, input, newDir));
      }
      return await this.withMapLock(id, async () => {
        if (await isTaken()) throw taken();
        return this.createMapAt(id, input, newDir);
      });
    } finally {
      // Is no longer there if all went well
      await fs.rm(newDir, { recursive: true, force: true });
    }
  }

  /** Call with the lock of the id, and only if nothing has it. `newDir` becomes the folder of the map. */
  private async createMapAt(id: string, input: CreateMapInput, newDir: string): Promise<MindmapDocument> {
    const mapDir = this.resolveMapDir(id);
    const title = input.title && withWholeCharacters(input.title);
    let doc: MindmapDocument;
    if (input.map !== undefined) {
      const supplied = withWholeCharactersInside(input.map as MindmapDocument);
      const now = new Date().toISOString();
      doc = computeLayout({
        ...supplied,
        id,
        title: title ?? supplied.title,
        revision: 1,
        // With an id chosen here it is a map of its own, and that is how to tell, see saveMap
        createdAt: (input.id !== undefined && supplied.createdAt) || now,
        updatedAt: now,
      });
    } else {
      doc = createMindmap({
        id,
        title,
      });
    }
    // A new title and new places may have made it one that could not be read again
    const validation = validateDocument(doc);
    if (!validation.valid) throw new ValidationError('Invalid map payload.', validation.errors);

    await this.writeMapFiles(newDir, doc);
    await this.putInPlace(newDir, mapDir);
    try {
      await syncFolder(this.dataDir);
    } catch (err) {
      await fs.rm(mapDir, { recursive: true, force: true });
      throw err;
    }
    return doc;
  }

  /**
   * A map created from another one (duplicate, second version after a conflict) gets its own copies of
   * the images it shows. If the other map was deleted, they come from the trash.
   */
  private async copyAssets(source: MindmapDocument, targetDir: string): Promise<void> {
    const filenames = [...referencedAssets(source)].filter((name) =>
      SAFE_ASSET_FILENAME_PATTERN.test(name),
    );
    if (filenames.length === 0) return;
    await fs.mkdir(path.join(targetDir, ASSETS_DIR_NAME));
    // Otherwise the other map could go to the trash in between, and its images would be in neither place
    await this.withMapLock(source.id, () => this.copyAssetsOf(source.id, filenames, targetDir));
    await syncFolder(path.join(targetDir, ASSETS_DIR_NAME));
  }

  /** Call with the lock of the source. */
  private async copyAssetsOf(sourceId: string, filenames: string[], targetDir: string): Promise<void> {
    const trashed = (await this.listTrash()).filter((item) => item.originalId === sourceId);
    const sourceDirs = [
      this.resolveMapDir(sourceId),
      ...trashed.map((item) => this.resolveTrashDir(item.id)),
    ];
    let isComplete = true;
    for (const filename of filenames) {
      let isCopied = false;
      for (const sourceDir of sourceDirs) {
        try {
          await copyFileSynced(
            this.resolveAssetFile(sourceDir, filename),
            this.resolveAssetFile(targetDir, filename),
          );
          isCopied = true;
          break;
        } catch (err) {
          if ((err as NodeJS.ErrnoException).code !== 'ENOENT') throw err;
        }
      }
      isComplete &&= isCopied;
    }
    // An image may have been missing all along. But the trash is not locked, and it can be emptied or restored
    if (isComplete) return;
    for (const item of trashed) {
      if (await pathExists(this.resolveTrashDir(item.id))) continue;
      throw new NotFoundError('The map the images belong to has just left the trash.');
    }
  }

  async getMap(id: string): Promise<MindmapDocument> {
    const mapDir = this.resolveMapDir(id);
    return named(await this.readMapJson(path.join(mapDir, MAP_JSON_FILE)), id);
  }

  /**
   * `expectedCreatedAt` is that of the version the change is based on. Without it, a change for a map that
   * was deleted for good would end up in a new one that has the same id and by chance the same revision.
   * It is not taken from `incoming`: after a conflict people may choose a version with another one.
   */
  async saveMap(
    id: string,
    incoming: unknown,
    expectedRevision?: number,
    expectedCreatedAt?: string,
  ): Promise<MindmapDocument> {
    assertValidEntityId(id, 'map id');

    if (
      expectedRevision !== undefined &&
      (typeof expectedRevision !== 'number' ||
        !Number.isInteger(expectedRevision) ||
        expectedRevision < 1)
    ) {
      throw new ValidationError('expectedRevision must be an integer >= 1.');
    }
    if (expectedCreatedAt !== undefined && typeof expectedCreatedAt !== 'string') {
      throw new ValidationError('expectedCreatedAt must be a string.');
    }

    const validation = validateDocument(incoming);
    if (!validation.valid) {
      throw new ValidationError('Invalid map document.', validation.errors);
    }
    const candidate = withWholeCharactersInside(incoming as MindmapDocument);
    assertNotTooDeep(candidate);
    if (candidate.id !== id) {
      throw new ValidationError(
        `Map id mismatch: URL has "${id}", payload has "${candidate.id}".`,
      );
    }

    return this.withMapLock(id, () =>
      this.replaceMap(id, (current) => {
        const isOther = expectedCreatedAt !== undefined && expectedCreatedAt !== current.createdAt;
        if (isOther || (expectedRevision !== undefined && expectedRevision !== current.revision)) {
          throw new ConflictError(current, expectedRevision ?? current.revision);
        }
        return {
          ...candidate,
          id,
          revision: current.revision + 1,
          updatedAt: new Date().toISOString(),
        };
      }),
    );
  }

  async moveToTrash(id: string): Promise<TrashItem> {
    assertValidEntityId(id, 'map id');

    return this.withMapLock(id, async () => {
      await this.init();
      const mapDir = this.resolveMapDir(id);
      const current = await this.readMapJson(path.join(mapDir, MAP_JSON_FILE));

      const trashId = await this.pickUniqueTrashId(id);
      const destination = this.resolveTrashDir(trashId);
      const wasPinned = (await this.knownPins()).includes(id);
      if (wasPinned) await this.setPinned(id, false);

      const meta: TrashItem = {
        id: trashId,
        originalId: id,
        title: current.title,
        deletedAt: new Date().toISOString(),
        revision: current.revision,
        nodeCount: Object.keys(current.nodes).length,
      };

      // Before it gets there, because from then on it may be restored or deleted for good at any moment
      const metaFile = path.join(mapDir, TRASH_META_FILE);
      await writeFileAtomic(metaFile, formatJson(wasPinned ? { ...meta, pinned: true } : meta));
      this.summaries.drop(id);
      try {
        await fs.rename(mapDir, destination);
      } catch (err) {
        await fs.unlink(metaFile).catch(() => {});
        throw err;
      }
      await syncFolder(this.trashDir);
      await syncFolder(this.dataDir);
      return meta;
    });
  }

  async listTrash(): Promise<TrashItem[]> {
    await this.init();
    const entries = await fs.readdir(this.trashDir, { withFileTypes: true });
    const items: TrashItem[] = [];

    for (const entry of entries) {
      if (!entry.isDirectory() || entry.name.startsWith('.') || !isValidId(entry.name)) {
        continue;
      }

      const itemDir = path.join(this.trashDir, entry.name);
      const metaPath = path.join(itemDir, TRASH_META_FILE);

      let meta: TrashItem | null = null;
      if (await pathExists(metaPath)) {
        try {
          const parsed = JSON.parse(await fs.readFile(metaPath, 'utf8')) as Partial<TrashItem>;
          if (typeof parsed.title === 'string' && typeof parsed.deletedAt === 'string') {
            meta = {
              id: entry.name,
              originalId: typeof parsed.originalId === 'string' ? parsed.originalId : entry.name,
              title: withWholeCharacters(parsed.title),
              deletedAt: parsed.deletedAt,
              revision: typeof parsed.revision === 'number' ? parsed.revision : 1,
              nodeCount: typeof parsed.nodeCount === 'number' ? parsed.nodeCount : 0,
            };
          }
        } catch {
          meta = null;
        }
      }

      if (!meta) {
        const mapPath = path.join(itemDir, MAP_JSON_FILE);
        if (await pathExists(mapPath)) {
          try {
            const doc = await this.readMapJson(mapPath);
            const stat = await fs.stat(itemDir);
            meta = {
              id: entry.name,
              originalId: doc.id,
              title: doc.title,
              deletedAt: stat.mtime.toISOString(),
              revision: doc.revision,
              nodeCount: Object.keys(doc.nodes).length,
            };
          } catch {
            continue;
          }
        }
      }

      if (meta) {
        items.push(meta);
      }
    }

    items.sort((a, b) => b.deletedAt.localeCompare(a.deletedAt));
    return items;
  }

  async getTrashedMap(trashId: string): Promise<MindmapDocument> {
    const itemDir = this.resolveTrashDir(trashId);
    const doc = await this.readMapJson(path.join(itemDir, MAP_JSON_FILE));
    return named(doc, (await this.readTrashMeta(itemDir)).originalId ?? doc.id);
  }

  /** What is known about a map in the trash apart from itself. Nothing if that is missing or damaged. */
  private async readTrashMeta(itemDir: string): Promise<{ originalId?: string; pinned: boolean }> {
    try {
      const parsed = JSON.parse(await fs.readFile(path.join(itemDir, TRASH_META_FILE), 'utf8')) as Record<string, unknown>;
      const { originalId, pinned } = parsed;
      return {
        ...(typeof originalId === 'string' && isValidId(originalId) ? { originalId } : {}),
        pinned: pinned === true,
      };
    } catch {
      return { pinned: false };
    }
  }

  async restoreFromTrash(trashId: string): Promise<RestoreTrashResult> {
    assertValidEntityId(trashId, 'trash id');

    return this.withLock(`trash:${trashId}`, async () => {
      await this.init();
      const sourceDir = this.resolveTrashDir(trashId);
      if (!(await pathExists(sourceDir))) {
        throw new NotFoundError(`Trash item "${trashId}" not found.`);
      }

      const doc = await this.readMapJson(path.join(sourceDir, MAP_JSON_FILE));
      const meta = await this.readTrashMeta(sourceDir);
      const originalId = meta.originalId ?? doc.id;

      return this.withFreeMapId(originalId, false, async (targetId) => {
        const targetDir = this.resolveMapDir(targetId);

        await this.putInPlace(sourceDir, targetDir);
        await fs.unlink(path.join(targetDir, TRASH_META_FILE)).catch(() => {});

        const restoredDoc: MindmapDocument = {
          ...doc,
          id: targetId,
          updatedAt: new Date().toISOString(),
        };

        await this.writeMapFiles(targetDir, restoredDoc);
        await syncFolder(this.dataDir);
        await syncFolder(this.trashDir);
        // The map is back in any case, the pin is not worth an error
        if (meta.pinned) await this.setPinned(targetId, true).catch(() => {});

        return {
          map: restoredDoc,
          restoredFrom: trashId,
          renamed: targetId !== originalId,
        };
      });
    });
  }

  async deleteFromTrash(trashId: string): Promise<void> {
    assertValidEntityId(trashId, 'trash id');

    return this.withLock(`trash:${trashId}`, async () => {
      const targetDir = this.resolveTrashDir(trashId);
      if (!(await pathExists(targetDir))) {
        throw new NotFoundError(`Trash item "${trashId}" not found.`);
      }
      await fs.rm(targetDir, { recursive: true, force: false });
    });
  }

  /** Reads only versions that are new since the last time. */
  async listHistory(id: string): Promise<HistoryVersionInfo[]> {
    const mapDir = this.resolveMapDir(id);
    const key = await keyOfFile(path.join(mapDir, MAP_JSON_FILE));
    const load = async () => (await this.loadMap(id)).doc;
    // There is only a summary if this very file is a valid map
    let current: NewerVersion = { key, load };
    if (key === null || !this.summaries.get(id, key)) {
      const loaded = await this.loadMap(id);
      current = { key: loaded.key, load: async () => loaded.doc };
    }

    const historyDir = path.join(mapDir, HISTORY_DIR_NAME);
    if (!(await pathExists(historyDir))) {
      return [];
    }
    const ids = (await fs.readdir(historyDir))
      .filter((name) => name.endsWith('.json'))
      .map((name) => name.slice(0, -'.json'.length))
      .filter((versionId) => isValidId(versionId));
    return this.historyList.list(id, current, newestFirst(ids).map((versionId) => path.join(historyDir, `${versionId}.json`)));
  }

  async getHistoryVersion(id: string, versionId: string): Promise<MindmapDocument> {
    const mapDir = this.resolveMapDir(id);
    await this.requireMap(mapDir);
    const snapshotPath = this.resolveHistoryFile(mapDir, versionId);
    return named(await this.readMapJson(snapshotPath), id);
  }

  async restoreHistoryVersion(id: string, versionId: string): Promise<MindmapDocument> {
    assertValidEntityId(id, 'map id');
    assertValidEntityId(versionId, 'version id');
    const file = this.resolveHistoryFile(this.resolveMapDir(id), versionId);
    const size = (await fs.stat(file).catch(() => null))?.size ?? 0;
    // Reading such a version alone still works, replacing another one by it does not
    if (heapNeededForFile(size) > 0 && this.room.isTooMuch(heapNeededFor(await fs.readFile(file)))) {
      throw new TooLargeForHeapError();
    }

    return this.withMapLock(id, () =>
      this.replaceMap(id, async (current) => ({
        ...(await this.readMapJson(file)),
        id,
        revision: current.revision + 1,
        updatedAt: new Date().toISOString(),
      })),
    );
  }

  // --- Etappe 3: Assets (Images & SVG Sketches) ---

  async saveAsset(mapId: string, { buffer, ...description }: SaveAssetInput): Promise<SaveAssetResult> {
    return this.addAsset(mapId, description, { size: buffer.byteLength, content: buffer });
  }

  /**
   * Like `saveAsset`, for a file that is still arriving. `describe` is called once all of it is here, because
   * the browser sends some of that after the file.
   */
  async receiveAsset(
    mapId: string,
    mimeType: string,
    source: AsyncIterable<Uint8Array>,
    describe: () => Promise<AssetDescription>,
  ): Promise<SaveAssetResult> {
    const received = await this.receive(mapId, normalizeMime(mimeType), source);
    try {
      return await this.addAsset(mapId, await describe(), received);
    } finally {
      if (received.content instanceof StagedFile) await received.content.discard();
    }
  }

  /** Reads `source` to its end in any case, otherwise the sender may not get to know what is wrong. */
  private async receive(mapId: string, mime: string, source: AsyncIterable<Uint8Array>): Promise<ReceivedAsset> {
    // Has to be looked into, and is small
    if (mime === 'image/svg+xml') {
      const chunks: Uint8Array[] = [];
      for await (const chunk of source) chunks.push(chunk);
      const content = Buffer.concat(chunks);
      return { size: content.length, content };
    }
    let size = 0;
    const counted = (async function* () {
      for await (const chunk of source) {
        size += chunk.length;
        yield chunk;
      }
    })();
    const content = MIME_TO_EXT.has(mime) && isValidId(mapId) ? await this.stage(mapId, counted) : null;
    for await (const _ of counted);
    return { size, content };
  }

  /** Writes what will be an image next to the others. Null if there is no such map, `source` may not have been read then. */
  private async stage(mapId: string, source: AsyncIterable<Uint8Array> | Uint8Array[]): Promise<StagedFile | null> {
    const assetsDir = await this.assetsDirOf(mapId);
    // The folder may be gone in the next moment
    return assetsDir === null ? null : StagedFile.receive(assetsDir, source).catch(unlessMissing);
  }

  /** Call with the lock of the map. */
  private async moveStaged(staged: StagedFile, mapDir: string, filename: string): Promise<void> {
    // The map was deleted while the file was written, and another one has its name now
    if (!(await staged.moveTo(this.resolveAssetFile(mapDir, filename)))) throw new NotFoundError('Map not found.');
  }

  /** Null if there is no such map. Never creates the folder of the map. */
  private async assetsDirOf(mapId: string): Promise<string | null> {
    const mapDir = this.resolveMapDir(mapId);
    if (!(await pathExists(path.join(mapDir, MAP_JSON_FILE)))) return null;
    const assetsDir = path.join(mapDir, ASSETS_DIR_NAME);
    try {
      await fs.mkdir(assetsDir);
      await syncFolder(mapDir);
    } catch (err) {
      const { code } = err as NodeJS.ErrnoException;
      if (code === 'ENOENT') return null;
      if (code !== 'EEXIST') throw err;
    }
    return assetsDir;
  }

  private async addAsset(
    mapId: string,
    input: AssetDescription,
    { size, content }: ReceivedAsset,
  ): Promise<SaveAssetResult> {
    assertValidEntityId(mapId, 'map id');

    const normalizedMime = normalizeMime(input.mimeType);
    const ext = MIME_TO_EXT.get(normalizedMime);
    if (!ext) {
      // Browsers do not always know the type of an HEIC file. These messages are shown to the user
      const heic = /hei[cf]/.test(normalizedMime) || /\.hei[cf]$/i.test(input.filename ?? '');
      throw new ValidationError(
        heic
          ? 'HEIC wird nicht unterstützt. Bitte als JPEG sichern.'
          : 'Dieses Format wird nicht unterstützt. Möglich sind PNG, JPEG, WebP, GIF und SVG.',
        [],
        heic ? 'heic_not_supported' : 'image_not_supported',
      );
    }

    if (input.type !== 'image' && input.type !== 'sketch') {
      throw new ValidationError('Asset type must be "image" or "sketch".');
    }

    if (input.type === 'sketch' && normalizedMime !== 'image/svg+xml') {
      throw new ValidationError('Sketches must use MIME type "image/svg+xml".');
    }

    if (size === 0) {
      throw new ValidationError('Asset file must not be empty.', [], 'empty_file');
    }

    if (size > MAX_ASSET_BYTES) {
      throw new ValidationError(ASSET_TOO_LARGE_MESSAGE, [], 'file_too_large');
    }

    if (normalizedMime === 'image/svg+xml' && content instanceof Uint8Array) {
      assertValidSvgBuffer(content);
    }

    const staged = content instanceof Uint8Array ? await this.stage(mapId, [content]) : content;
    // If the map has come back while the file was arriving, there is no file
    if (!staged) throw new NotFoundError('Map not found.');
    const work = this.withMapLock(mapId, async () => {
      const mapDir = this.resolveMapDir(mapId);
      await this.requireMap(mapDir);

      const safeFilename = await this.pickUniqueAssetFilename(
        path.join(mapDir, ASSETS_DIR_NAME),
        input.filename,
        input.type === 'sketch' ? 'sketch' : 'img',
        ext,
      );

      await this.moveStaged(staged, mapDir, safeFilename);

      const attachment: NodeAttachment = {
        id: generateId('att'),
        type: input.type,
        filename: safeFilename,
        mimeType: normalizedMime,
        createdAt: new Date().toISOString(),
      };
      if (typeof input.width === 'number' && Number.isFinite(input.width) && input.width > 0) {
        attachment.width = Math.round(input.width);
      }
      if (typeof input.height === 'number' && Number.isFinite(input.height) && input.height > 0) {
        attachment.height = Math.round(input.height);
      }
      const name = input.filename?.trim() ?? '';
      if (typeof input.alt === 'string' && input.alt.length > 0) {
        attachment.alt = input.alt;
      } else if (/[^a-zA-Z0-9._-]/.test(name)) {
        // The file cannot be called like that, so this is where the user finds it
        attachment.alt = withWholeCharacters(path.basename(name, path.extname(name)).normalize('NFC').slice(0, 200));
      }

      return {
        attachment,
        url: `/api/maps/${mapId}/assets/${safeFilename}`,
      };
    });
    return work.finally(() => staged.discard());
  }

  async updateAsset(
    mapId: string,
    filename: string,
    buffer: Uint8Array,
  ): Promise<UpdateAssetResult> {
    assertValidEntityId(mapId, 'map id');
    assertValidAssetFilename(filename);

    if (path.extname(filename).toLowerCase() !== '.svg') {
      throw new ValidationError('Only SVG sketch assets (.svg) can be updated in place.');
    }

    if (buffer.byteLength === 0) {
      throw new ValidationError('SVG content must not be empty.');
    }

    if (buffer.byteLength > MAX_ASSET_BYTES) {
      throw new ValidationError(ASSET_TOO_LARGE_MESSAGE, [], 'file_too_large');
    }

    assertValidSvgBuffer(buffer);

    const staged = await this.stage(mapId, [buffer]);
    if (!staged) throw new NotFoundError('Map not found.');
    const work = this.withMapLock(mapId, async () => {
      const mapDir = this.resolveMapDir(mapId);
      await this.requireMap(mapDir);

      if (!(await pathExists(this.resolveAssetFile(mapDir, filename)))) {
        throw new NotFoundError(`Asset "${filename}" not found.`);
      }

      await this.moveStaged(staged, mapDir, filename);
      return {
        filename,
        mimeType: 'image/svg+xml',
        size: buffer.byteLength,
        url: `/api/maps/${mapId}/assets/${filename}`,
      };
    });
    return work.finally(() => staged.discard());
  }

  async openAsset(mapId: string, filename: string): Promise<OpenAsset> {
    const mapDir = this.resolveMapDir(mapId);
    await this.requireMap(mapDir);

    const handle = await fs.open(this.resolveAssetFile(mapDir, filename), 'r').catch(unlessMissing);
    try {
      const now = Date.now();
      const stat = await handle?.stat({ bigint: true });
      if (!handle || !stat?.isFile()) throw new NotFoundError(`Asset "${filename}" not found.`);
      const size = Number(stat.size);
      const mimeType = EXT_TO_MIME[path.extname(filename).toLowerCase()] ?? 'application/octet-stream';
      // Not past the size that was announced, even if somebody makes the file longer right now. Whoever gets a
      // mixture because of that asks for it with a key that no file has any more
      const stream =
        size > 0
          ? handle.createReadStream({ end: size - 1, highWaterMark: ASSET_CHUNK_BYTES })
          : handle.createReadStream();
      return { stream, size, mimeType, key: isSettled(stat, now) ? fileKey(stat) : null };
    } catch (err) {
      await handle?.close();
      throw err;
    }
  }

  /**
   * Returns false if the file stays: undo and older versions would show a broken image without it. Apps
   * ask for this before they save the map without the image, so the current version counts as well.
   */
  async deleteAsset(mapId: string, filename: string): Promise<boolean> {
    assertValidEntityId(mapId, 'map id');
    assertValidAssetFilename(filename);

    const mapDir = this.resolveMapDir(mapId);
    await this.requireMap(mapDir);
    // Takes seconds for large maps. With the lock, only what was saved meanwhile is left to read
    const searched = new Set<string>();
    const isInHistory = await this.historyUses(mapDir, filename, searched);
    return this.withMapLock(mapId, async () => {
      const current = await this.readMapJson(path.join(mapDir, MAP_JSON_FILE));

      const targetPath = this.resolveAssetFile(mapDir, filename);
      if (isInHistory || referencedAssets(current).has(filename) || (await this.historyUses(mapDir, filename, searched))) {
        return false;
      }
      try {
        await fs.unlink(targetPath);
        return true;
      } catch (err) {
        if ((err as NodeJS.ErrnoException).code === 'ENOENT') {
          throw new NotFoundError(`Asset "${filename}" not found.`);
        }
        throw err;
      }
    });
  }

  /** Skips the versions in `searched` and adds all it has looked into. */
  private async historyUses(mapDir: string, filename: string, searched: Set<string>): Promise<boolean> {
    const historyDir = path.join(mapDir, HISTORY_DIR_NAME);
    if (!(await pathExists(historyDir))) return false;
    for (const name of await fs.readdir(historyDir)) {
      if (!name.endsWith('.json') || name.startsWith('.') || searched.has(name)) continue;
      searched.add(name);
      try {
        const doc = await this.readMapJson(path.join(historyDir, name));
        if (referencedAssets(doc).has(filename)) return true;
      } catch {
        // An unreadable version cannot be restored either
      }
    }
    return false;
  }

  /**
   * Everything that belongs into a backup: `pins.json` and the files of every map, one after the other. It goes
   * by the folders and not by the list, so that a damaged or copied map is in there as well. What disappears in
   * the meantime is left out, any other error ends the backup.
   */
  async *backupEntries(): AsyncGenerator<ZipEntry> {
    const pins = await readIfFile(path.join(this.dataDir, PINS_FILE));
    if (pins) yield { name: PINS_FILE, content: inPieces(pins) };

    const ids = (await fs.readdir(this.dataDir, { withFileTypes: true }))
      .filter((entry) => entry.isDirectory() && isValidId(entry.name))
      .map((entry) => entry.name)
      .sort();
    for (const id of ids) {
      const mapDir = this.resolveMapDir(id);
      // Not in the middle of saving, so that both show the same
      const files = await this.withMapLock(id, async () => [
        [MAP_JSON_FILE, await readIfFile(path.join(mapDir, MAP_JSON_FILE))] as const,
        [MAP_MD_FILE, await readIfFile(path.join(mapDir, MAP_MD_FILE))] as const,
      ]);
      for (const [name, content] of files) {
        if (content) yield { name: `${id}/${name}`, content: inPieces(content) };
      }

      // Images are saved before the map that shows them, so all of them are there by now
      const assetsDir = path.join(mapDir, ASSETS_DIR_NAME);
      const assets = await fs.readdir(assetsDir, { withFileTypes: true }).catch(unlessMissing);
      const names = (assets ?? [])
        .filter((entry) => entry.isFile() && SAFE_ASSET_FILENAME_PATTERN.test(entry.name))
        .map((entry) => entry.name)
        .sort();
      for (const name of names) {
        const handle = await fs.open(path.join(assetsDir, name), 'r').catch(unlessMissing);
        if (!handle) continue;
        try {
          yield { name: `${id}/${ASSETS_DIR_NAME}/${name}`, content: piecesOf(handle) };
        } finally {
          await handle.close();
        }
      }
    }
  }
}
