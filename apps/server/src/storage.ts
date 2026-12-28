import { randomBytes } from 'node:crypto';
import * as fs from 'node:fs/promises';
import * as path from 'node:path';
import {
  computeLayout,
  createMindmap,
  generateMarkdown,
  isValidId,
  slugifyTitle,
  validateDocument,
  type MindmapDocument,
} from '@mindmap/core';
import {
  AlreadyExistsError,
  ConflictError,
  InvalidIdError,
  NotFoundError,
  ValidationError,
} from './errors.js';

export const HISTORY_LIMIT = 20;

const TRASH_DIR_NAME = '.trash';
const TRASH_META_FILE = '.trash-meta.json';
const HISTORY_DIR_NAME = '.history';
const ASSETS_DIR_NAME = 'assets';
const MAP_JSON_FILE = 'map.json';
const MAP_MD_FILE = 'map.md';

export interface MapSummary {
  id: string;
  title: string;
  createdAt: string;
  updatedAt: string;
  revision: number;
  nodeCount: number;
}

export interface TrashItem {
  id: string;
  originalId: string;
  title: string;
  deletedAt: string;
  revision: number;
  nodeCount: number;
}

export interface HistoryVersionInfo {
  versionId: string;
  revision: number;
  savedAt: string;
  title: string;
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

/**
 * Writes a file atomically: temp file in same directory -> fsync -> close -> rename.
 * Cleans up the temporary file if any step fails.
 */
export async function writeFileAtomic(filePath: string, content: string): Promise<void> {
  const dir = path.dirname(filePath);
  const base = path.basename(filePath);
  await fs.mkdir(dir, { recursive: true });

  const suffix = `${process.pid}.${randomBytes(6).toString('hex')}`;
  const tmpPath = path.join(dir, `.${base}.tmp.${suffix}`);
  let handle: fs.FileHandle | undefined;

  try {
    handle = await fs.open(tmpPath, 'wx', 0o644);
    await handle.writeFile(content, 'utf8');
    await handle.sync();
    await handle.close();
    handle = undefined;
    await fs.rename(tmpPath, filePath);
  } catch (err) {
    if (handle) {
      await handle.close().catch(() => {});
    }
    await fs.unlink(tmpPath).catch(() => {});
    throw err;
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

export class FileSystemStorage {
  readonly dataDir: string;
  readonly trashDir: string;
  private readonly locks = new Map<string, Promise<unknown>>();
  private snapshotCounter = 0;

  constructor(dataDir: string) {
    this.dataDir = path.resolve(dataDir);
    this.trashDir = path.join(this.dataDir, TRASH_DIR_NAME);
  }

  async init(): Promise<void> {
    await fs.mkdir(this.dataDir, { recursive: true });
    await fs.mkdir(this.trashDir, { recursive: true });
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

  private async readMapJson(filePath: string): Promise<MindmapDocument> {
    let raw: string;
    try {
      raw = await fs.readFile(filePath, 'utf8');
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code === 'ENOENT') {
        throw new NotFoundError('Map not found.');
      }
      throw err;
    }

    let parsed: unknown;
    try {
      parsed = JSON.parse(raw);
    } catch {
      throw new ValidationError(`Corrupted JSON in "${path.basename(filePath)}".`);
    }

    const validation = validateDocument(parsed);
    if (!validation.valid) {
      throw new ValidationError('Stored map failed validation.', validation.errors);
    }

    return parsed as MindmapDocument;
  }

  private async writeMapFiles(mapDir: string, doc: MindmapDocument): Promise<void> {
    await fs.mkdir(path.join(mapDir, ASSETS_DIR_NAME), { recursive: true });
    await fs.mkdir(path.join(mapDir, HISTORY_DIR_NAME), { recursive: true });
    await writeFileAtomic(path.join(mapDir, MAP_JSON_FILE), formatJson(doc));
    await writeFileAtomic(path.join(mapDir, MAP_MD_FILE), generateMarkdown(doc));
  }

  private async pickUniqueMapId(baseSlug: string): Promise<string> {
    const base = isValidId(baseSlug) ? baseSlug : 'mindmap';
    if (!(await pathExists(path.join(this.dataDir, base)))) {
      return base;
    }

    for (let i = 2; i < 10000; i++) {
      const candidate = `${base}-${i}`;
      if (isValidId(candidate) && !(await pathExists(path.join(this.dataDir, candidate)))) {
        return candidate;
      }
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

  private async saveHistorySnapshot(mapDir: string, doc: MindmapDocument): Promise<string> {
    const historyDir = path.join(mapDir, HISTORY_DIR_NAME);
    await fs.mkdir(historyDir, { recursive: true });

    this.snapshotCounter = (this.snapshotCounter + 1) % 10000;
    const revPart = String(doc.revision).padStart(6, '0');
    const tsPart = String(Date.now()).padStart(13, '0');
    const seqPart = String(this.snapshotCounter).padStart(4, '0');
    const randPart = randomBytes(2).toString('hex');
    const versionId = `rev-${revPart}-${tsPart}-${seqPart}-${randPart}`;

    const snapshotPath = path.join(historyDir, `${versionId}.json`);
    await writeFileAtomic(snapshotPath, formatJson(doc));

    await this.pruneHistory(historyDir);
    return versionId;
  }

  private async pruneHistory(historyDir: string): Promise<void> {
    const entries = await fs.readdir(historyDir);
    const jsonFiles = entries
      .filter((name) => name.endsWith('.json') && !name.startsWith('.'))
      .sort();

    if (jsonFiles.length <= HISTORY_LIMIT) {
      return;
    }

    const toDelete = jsonFiles.slice(0, jsonFiles.length - HISTORY_LIMIT);
    for (const file of toDelete) {
      await fs.unlink(path.join(historyDir, file)).catch(() => {});
    }
  }

  async listMaps(): Promise<MapSummary[]> {
    await this.init();
    const entries = await fs.readdir(this.dataDir, { withFileTypes: true });
    const summaries: MapSummary[] = [];

    for (const entry of entries) {
      if (!entry.isDirectory() || entry.name.startsWith('.')) {
        continue;
      }
      if (!isValidId(entry.name)) {
        continue;
      }
      const mapFile = path.join(this.dataDir, entry.name, MAP_JSON_FILE);
      if (!(await pathExists(mapFile))) {
        continue;
      }
      try {
        const doc = await this.readMapJson(mapFile);
        summaries.push({
          id: doc.id,
          title: doc.title,
          createdAt: doc.createdAt,
          updatedAt: doc.updatedAt,
          revision: doc.revision,
          nodeCount: Object.keys(doc.nodes).length,
        });
      } catch {
        // Ignore unreadable or corrupted directories when listing
      }
    }

    summaries.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
    return summaries;
  }

  async createMap(input: CreateMapInput = {}): Promise<MindmapDocument> {
    await this.init();

    let id: string;
    if (input.id !== undefined) {
      assertValidEntityId(input.id, 'map id');
      id = input.id;
    } else {
      const baseSlug = slugifyTitle(input.title ?? 'neue-mindmap');
      id = await this.pickUniqueMapId(baseSlug);
    }

    return this.withLock(`map:${id}`, async () => {
      const mapDir = this.resolveMapDir(id);
      if (await pathExists(mapDir)) {
        throw new AlreadyExistsError(`Map "${id}" already exists.`);
      }

      let doc: MindmapDocument;
      if (input.map !== undefined) {
        const validation = validateDocument(input.map);
        if (!validation.valid) {
          throw new ValidationError('Invalid map payload.', validation.errors);
        }
        const supplied = input.map as MindmapDocument;
        const now = new Date().toISOString();
        doc = computeLayout({
          ...supplied,
          id,
          title: input.title ?? supplied.title,
          revision: 1,
          createdAt: supplied.createdAt || now,
          updatedAt: now,
        });
      } else {
        doc = createMindmap({
          id,
          title: input.title,
        });
      }

      await this.writeMapFiles(mapDir, doc);
      return doc;
    });
  }

  async getMap(id: string): Promise<MindmapDocument> {
    const mapDir = this.resolveMapDir(id);
    return this.readMapJson(path.join(mapDir, MAP_JSON_FILE));
  }

  async saveMap(
    id: string,
    incoming: unknown,
    expectedRevision?: number,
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

    const validation = validateDocument(incoming);
    if (!validation.valid) {
      throw new ValidationError('Invalid map document.', validation.errors);
    }
    const candidate = incoming as MindmapDocument;
    if (candidate.id !== id) {
      throw new ValidationError(
        `Map id mismatch: URL has "${id}", payload has "${candidate.id}".`,
      );
    }

    return this.withLock(`map:${id}`, async () => {
      const mapDir = this.resolveMapDir(id);
      const current = await this.readMapJson(path.join(mapDir, MAP_JSON_FILE));

      if (expectedRevision !== undefined && expectedRevision !== current.revision) {
        throw new ConflictError(current, expectedRevision);
      }

      // Preserve current version in .history/ before overwriting
      await this.saveHistorySnapshot(mapDir, current);

      const nextDoc: MindmapDocument = {
        ...candidate,
        id,
        revision: current.revision + 1,
        updatedAt: new Date().toISOString(),
      };

      await this.writeMapFiles(mapDir, nextDoc);
      return nextDoc;
    });
  }

  async moveToTrash(id: string): Promise<TrashItem> {
    assertValidEntityId(id, 'map id');

    return this.withLock(`map:${id}`, async () => {
      await this.init();
      const mapDir = this.resolveMapDir(id);
      const current = await this.readMapJson(path.join(mapDir, MAP_JSON_FILE));

      const trashId = await this.pickUniqueTrashId(id);
      const destination = this.resolveTrashDir(trashId);

      await fs.rename(mapDir, destination);

      const meta: TrashItem = {
        id: trashId,
        originalId: id,
        title: current.title,
        deletedAt: new Date().toISOString(),
        revision: current.revision,
        nodeCount: Object.keys(current.nodes).length,
      };

      await writeFileAtomic(path.join(destination, TRASH_META_FILE), formatJson(meta));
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
              title: parsed.title,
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

  async restoreFromTrash(trashId: string): Promise<RestoreTrashResult> {
    assertValidEntityId(trashId, 'trash id');

    return this.withLock(`trash:${trashId}`, async () => {
      await this.init();
      const sourceDir = this.resolveTrashDir(trashId);
      if (!(await pathExists(sourceDir))) {
        throw new NotFoundError(`Trash item "${trashId}" not found.`);
      }

      const doc = await this.readMapJson(path.join(sourceDir, MAP_JSON_FILE));
      let originalId = doc.id;

      const metaPath = path.join(sourceDir, TRASH_META_FILE);
      if (await pathExists(metaPath)) {
        try {
          const parsed = JSON.parse(await fs.readFile(metaPath, 'utf8')) as Partial<TrashItem>;
          if (typeof parsed.originalId === 'string' && isValidId(parsed.originalId)) {
            originalId = parsed.originalId;
          }
        } catch {
          // Use doc.id fallback
        }
      }

      const targetId = await this.pickUniqueMapId(originalId);
      const targetDir = this.resolveMapDir(targetId);

      await fs.rename(sourceDir, targetDir);
      await fs.unlink(path.join(targetDir, TRASH_META_FILE)).catch(() => {});

      const restoredDoc: MindmapDocument = {
        ...doc,
        id: targetId,
        updatedAt: new Date().toISOString(),
      };

      await this.writeMapFiles(targetDir, restoredDoc);

      return {
        map: restoredDoc,
        restoredFrom: trashId,
        renamed: targetId !== originalId,
      };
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

  async listHistory(id: string): Promise<HistoryVersionInfo[]> {
    const mapDir = this.resolveMapDir(id);
    // Ensure map exists
    await this.readMapJson(path.join(mapDir, MAP_JSON_FILE));

    const historyDir = path.join(mapDir, HISTORY_DIR_NAME);
    if (!(await pathExists(historyDir))) {
      return [];
    }

    const entries = await fs.readdir(historyDir);
    const jsonFiles = entries
      .filter((name) => name.endsWith('.json') && !name.startsWith('.'))
      .sort()
      .reverse();

    const versions: HistoryVersionInfo[] = [];
    for (const filename of jsonFiles) {
      const versionId = filename.slice(0, -'.json'.length);
      if (!isValidId(versionId)) continue;
      const filePath = path.join(historyDir, filename);
      try {
        const doc = await this.readMapJson(filePath);
        versions.push({
          versionId,
          revision: doc.revision,
          savedAt: doc.updatedAt,
          title: doc.title,
          nodeCount: Object.keys(doc.nodes).length,
        });
      } catch {
        // Skip unreadable snapshots
      }
    }

    return versions;
  }

  async restoreHistoryVersion(id: string, versionId: string): Promise<MindmapDocument> {
    assertValidEntityId(id, 'map id');
    assertValidEntityId(versionId, 'version id');

    return this.withLock(`map:${id}`, async () => {
      const mapDir = this.resolveMapDir(id);
      const current = await this.readMapJson(path.join(mapDir, MAP_JSON_FILE));
      const snapshotPath = this.resolveHistoryFile(mapDir, versionId);
      const snapshot = await this.readMapJson(snapshotPath);

      // Save current state to history before restoring older snapshot
      await this.saveHistorySnapshot(mapDir, current);

      const restored: MindmapDocument = {
        ...snapshot,
        id,
        revision: current.revision + 1,
        updatedAt: new Date().toISOString(),
      };

      await this.writeMapFiles(mapDir, restored);
      return restored;
    });
  }
}
