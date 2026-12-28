import type { MindmapDocument, NodeColorId } from '@mindmap/core';
import { computeTotalTaskProgress, extractFirstBranchColors } from '../utils/format';

const PENDING_PREFIX = 'mindmap:pending:';
const CACHE_PREFIX = 'mindmap:cache:';
const META_PREFIX = 'mindmap:meta:';
const KEY_THEME = 'mm.theme';
const KEY_SIDEBAR = 'mm.sidebar';
const KEY_LAST_MAP = 'mm.lastMapId';
const KEY_LAST_COLOR = 'mm.lastColor';

export type ThemePreference = 'system' | 'light' | 'dark';

export interface PendingSaveEntry {
  mapId: string;
  doc: MindmapDocument;
  expectedRevision: number;
  savedLocallyAt: string;
}

export interface MapMetaCache {
  revision: number;
  taskDone: number;
  taskTotal: number;
  branchColors: NodeColorId[];
}

function safeGet(key: string): string | null {
  try {
    return window.localStorage.getItem(key);
  } catch {
    return null;
  }
}

function safeSet(key: string, value: string): void {
  try {
    window.localStorage.setItem(key, value);
  } catch {
    /* ignore storage quota or private mode errors */
  }
}

function safeRemove(key: string): void {
  try {
    window.localStorage.removeItem(key);
  } catch {
    /* ignore */
  }
}

export function savePending(
  mapId: string,
  doc: MindmapDocument,
  expectedRevision: number,
): void {
  const entry: PendingSaveEntry = {
    mapId,
    doc,
    expectedRevision,
    savedLocallyAt: new Date().toISOString(),
  };
  safeSet(`${PENDING_PREFIX}${mapId}`, JSON.stringify(entry));
  saveMapMetaFromDoc(doc);
}

export function loadPending(mapId: string): PendingSaveEntry | null {
  const raw = safeGet(`${PENDING_PREFIX}${mapId}`);
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw) as Partial<PendingSaveEntry>;
    if (
      parsed &&
      parsed.doc &&
      typeof parsed.expectedRevision === 'number' &&
      typeof parsed.mapId === 'string'
    ) {
      return parsed as PendingSaveEntry;
    }
    return null;
  } catch {
    return null;
  }
}

export function clearPending(mapId: string): void {
  safeRemove(`${PENDING_PREFIX}${mapId}`);
}

export function listPendingEntries(): PendingSaveEntry[] {
  const result: PendingSaveEntry[] = [];
  try {
    for (let i = 0; i < window.localStorage.length; i++) {
      const key = window.localStorage.key(i);
      if (key && key.startsWith(PENDING_PREFIX)) {
        const mapId = key.slice(PENDING_PREFIX.length);
        const entry = loadPending(mapId);
        if (entry) result.push(entry);
      }
    }
  } catch {
    /* ignore */
  }
  return result;
}

export function saveOfflineCache(doc: MindmapDocument): void {
  safeSet(`${CACHE_PREFIX}${doc.id}`, JSON.stringify(doc));
  saveMapMetaFromDoc(doc);
}

export function loadOfflineCache(mapId: string): MindmapDocument | null {
  const raw = safeGet(`${CACHE_PREFIX}${mapId}`);
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw) as MindmapDocument;
    if (parsed && parsed.id === mapId && parsed.nodes && parsed.rootId) {
      return parsed;
    }
    return null;
  } catch {
    return null;
  }
}

export function saveMapMetaFromDoc(doc: MindmapDocument): MapMetaCache {
  const progress = computeTotalTaskProgress(doc);
  const meta: MapMetaCache = {
    revision: doc.revision,
    taskDone: progress.done,
    taskTotal: progress.total,
    branchColors: extractFirstBranchColors(doc, 3),
  };
  safeSet(`${META_PREFIX}${doc.id}`, JSON.stringify(meta));
  return meta;
}

export function loadMapMeta(mapId: string): MapMetaCache | null {
  const raw = safeGet(`${META_PREFIX}${mapId}`);
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw) as Partial<MapMetaCache>;
    if (
      parsed &&
      typeof parsed.revision === 'number' &&
      typeof parsed.taskDone === 'number' &&
      typeof parsed.taskTotal === 'number' &&
      Array.isArray(parsed.branchColors)
    ) {
      return parsed as MapMetaCache;
    }
    return null;
  } catch {
    return null;
  }
}

export function getThemePreference(): ThemePreference {
  const raw = safeGet(KEY_THEME);
  if (raw === 'light' || raw === 'dark' || raw === 'system') return raw;
  return 'system';
}

export function setThemePreference(pref: ThemePreference): void {
  safeSet(KEY_THEME, pref);
}

export function getSidebarPreference(defaultOpen: boolean): boolean {
  const raw = safeGet(KEY_SIDEBAR);
  if (raw === '1') return true;
  if (raw === '0') return false;
  return defaultOpen;
}

export function setSidebarPreference(open: boolean): void {
  safeSet(KEY_SIDEBAR, open ? '1' : '0');
}

export function getLastOpenedMapId(): string | null {
  return safeGet(KEY_LAST_MAP);
}

export function setLastOpenedMapId(id: string | null): void {
  if (id) {
    safeSet(KEY_LAST_MAP, id);
  } else {
    safeRemove(KEY_LAST_MAP);
  }
}

export function getLastUsedColor(): NodeColorId | null {
  const raw = safeGet(KEY_LAST_COLOR);
  if (
    raw === 'blue' ||
    raw === 'teal' ||
    raw === 'green' ||
    raw === 'amber' ||
    raw === 'orange' ||
    raw === 'red' ||
    raw === 'purple' ||
    raw === 'slate'
  ) {
    return raw;
  }
  return null;
}

export function setLastUsedColor(color: NodeColorId | null): void {
  if (color) {
    safeSet(KEY_LAST_COLOR, color);
  } else {
    safeRemove(KEY_LAST_COLOR);
  }
}
