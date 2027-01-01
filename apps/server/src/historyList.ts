import * as path from 'node:path';
import type { MindmapDocument } from '@mindmap/core';
import { inParallel, keyOfFile } from './fileCache.js';
import { countChanges, type VersionChanges } from './history.js';

export interface HistoryVersionInfo {
  versionId: string;
  revision: number;
  savedAt: string;
  title: string;
  nodeCount: number;
  /** What happened after this version, up to the next newer one in the list or the current map. */
  changesAfter: VersionChanges;
}

/** A row is right as long as its own file and the next newer one are the same, because it compares them. */
interface Row {
  key: string;
  newerKey: string | null;
  /** Null for a file that is not a valid map. Then only its own key counts. */
  info: HistoryVersionInfo | null;
}

export interface VersionFile {
  /** Null if it cannot be told later on whether the file is still the same. */
  key: string | null;
  /** Null if the file is not a valid map. */
  doc: MindmapDocument | null;
}

/** A file whose content is only read if somebody needs it. */
export interface NewerVersion {
  key: string | null;
  load(): Promise<MindmapDocument>;
}

const MAX_MAPS = 20;
const PARALLEL_STATS = 16;

const nextTurn = () => new Promise<void>((resolve) => setImmediate(resolve));

/** The list of versions of a map. Remembers the rows, never the maps, they would need far too much memory. */
export class HistoryList {
  /** The one that was asked for last is at the end. */
  private readonly maps = new Map<string, Map<string, Row>>();

  /** `read` fails if the file cannot be read at all. */
  constructor(private readonly read: (filePath: string) => Promise<VersionFile>) {}

  /** `files` are sorted from new to old. Files that are no valid maps are left out. */
  async list(id: string, current: NewerVersion, files: string[]): Promise<HistoryVersionInfo[]> {
    const known = this.maps.get(id);
    if (known) {
      try {
        return await this.collect(id, current, files, known);
      } catch {
        // A file that a known row was about is gone by now, and the next row needs it. Read them one by one
      }
    }
    return this.collect(id, current, files, new Map());
  }

  private async collect(
    id: string,
    current: NewerVersion,
    files: string[],
    known: Map<string, Row>,
  ): Promise<HistoryVersionInfo[]> {
    const keys = await inParallel(files, PARALLEL_STATS, (file) => (known.has(file) ? keyOfFile(file) : null));
    const rows = new Map<string, Row>();
    const versions: HistoryVersionInfo[] = [];
    let newer = current;

    for (const [i, file] of files.entries()) {
      const row = known.get(file);
      if (row && row.key === keys[i] && (row.info === null || row.newerKey === newer.key)) {
        rows.set(file, row);
        if (row.info === null) continue;
        versions.push(row.info);
        newer = { key: row.key, load: () => this.readValid(file) };
        continue;
      }

      const version = await this.read(file).catch(() => null);
      if (!version) continue;
      const { key, doc } = version;
      if (!doc) {
        if (key !== null) rows.set(file, { key, newerKey: null, info: null });
        continue;
      }
      const newerDoc = await newer.load();
      // Large maps take a while, others get their answer in between
      await nextTurn();
      const info: HistoryVersionInfo = {
        versionId: path.basename(file, '.json'),
        revision: doc.revision,
        savedAt: doc.updatedAt,
        title: doc.title,
        nodeCount: Object.keys(doc.nodes).length,
        changesAfter: countChanges(doc, newerDoc),
      };
      versions.push(info);
      if (key !== null && newer.key !== null) rows.set(file, { key, newerKey: newer.key, info });
      newer = { key, load: async () => doc };
    }

    this.maps.delete(id);
    this.maps.set(id, rows);
    if (this.maps.size > MAX_MAPS) this.maps.delete(this.maps.keys().next().value!);
    return versions.map((info) => ({ ...info, changesAfter: { ...info.changesAfter } }));
  }

  private async readValid(file: string): Promise<MindmapDocument> {
    const { doc } = await this.read(file);
    if (!doc) throw new Error(`"${path.basename(file)}" has changed.`);
    return doc;
  }
}
