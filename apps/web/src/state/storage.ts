import type { MindmapDocument, NodeColorId } from '@mindmap/core';
import type { MapSummary } from '../api/client';
import type { QuickNote } from './quickNotes';
import type { ViewAnchor } from '../utils/camera';

const PENDING_PREFIX = 'mindmap:pending:';
/** Kept apart from the pending entry because it changes without the document changing. */
const SENT_PREFIX = 'mindmap:sent:';
/** One key per note, so that two tabs do not overwrite each other's notes. */
const NOTE_PREFIX = 'mindmap:note:';
const CACHE_PREFIX = 'mindmap:cache:';
/** Ids of the cached maps, last opened at the end. */
const KEY_CACHE_ORDER = 'mm.cacheOrder';
const MAX_CACHED_MAPS = 30;
const VIEW_PREFIX = 'mindmap:view:';
const KEY_MAP_LIST = 'mindmap:list';
const KEY_RESUME = 'mm.resume';
const KEY_THEME = 'mm.theme';
const KEY_SIDEBAR = 'mm.sidebar';
const KEY_OPENED = 'mm.openedMaps';
const MAX_OPENED = 50;
const KEY_LAST_COLOR = 'mm.lastColor';

export type ThemePreference = 'system' | 'light' | 'dark';

export interface PendingSaveEntry {
  mapId: string;
  doc: MindmapDocument;
  expectedRevision: number;
  /** Of the version this is based on, see `SavedVersion`. Missing in entries of older versions of the app. */
  expectedCreatedAt?: string;
  savedLocallyAt: string;
  /** Created on this device, the server does not have it yet. */
  isNew?: boolean;
  /** Changes with every write, so one tab never removes what another tab stored. */
  stamp?: string;
  /** Fingerprints of versions that were sent since the last confirmed save, see contentHash. */
  sent?: string[];
}

export type MapViewMode = 'mindmap' | 'outline';

/** How a map was left, so that it opens the same way again. */
export interface MapView {
  mode: MapViewMode;
  selectedId: string | null;
  camera: ViewAnchor | null;
}

/** The app was last seen in this map. */
export interface ResumePoint {
  mapId: string;
  at: number;
}

function safeGet(key: string): string | null {
  try {
    return window.localStorage.getItem(key);
  } catch {
    return null;
  }
}

/** Returns false if the browser refuses, usually because its storage is full. */
function safeSet(key: string, value: string): boolean {
  try {
    window.localStorage.setItem(key, value);
    return true;
  } catch {
    return false;
  }
}

function safeRemove(key: string): void {
  try {
    window.localStorage.removeItem(key);
  } catch {
    /* ignore */
  }
}

/** Cached maps, the one opened longest ago first. Maps cached by older versions come before all others. */
function listCachedMapIds(): string[] {
  let order: string[] = [];
  try {
    const parsed: unknown = JSON.parse(safeGet(KEY_CACHE_ORDER) ?? '[]');
    if (Array.isArray(parsed)) order = parsed.filter((id): id is string => typeof id === 'string');
  } catch {
    /* start with an empty order */
  }
  const cached = listKeys(CACHE_PREFIX);
  return [...cached.filter((id) => !order.includes(id)), ...order.filter((id) => cached.includes(id))];
}

/** Ids of all entries with this prefix. */
function listKeys(prefix: string): string[] {
  const ids: string[] = [];
  try {
    for (let i = 0; i < window.localStorage.length; i++) {
      const key = window.localStorage.key(i);
      if (key?.startsWith(prefix)) ids.push(key.slice(prefix.length));
    }
  } catch {
    /* no access to the storage */
  }
  return ids;
}

/** Makes room by dropping cached maps, oldest first. Unsent changes are never touched. */
function setMakingRoom(key: string, value: string): boolean {
  if (safeSet(key, value)) return true;
  for (const id of listCachedMapIds()) {
    safeRemove(`${CACHE_PREFIX}${id}`);
    if (safeSet(key, value)) return true;
  }
  return false;
}

/** Returns false if the changes could not be stored on this device. */
export function savePending(entry: PendingSaveEntry): boolean {
  const { sent, ...rest } = entry;
  const stored = setMakingRoom(`${PENDING_PREFIX}${entry.mapId}`, JSON.stringify(rest));
  // They belong to the version that is stored: an older one must not pass for the successor of a newer one
  if (stored) saveSentHashes(entry.mapId, sent ?? []);
  return stored;
}

export function saveSentHashes(mapId: string, hashes: string[]): void {
  const key = `${SENT_PREFIX}${mapId}`;
  if (hashes.length > 0) setMakingRoom(key, JSON.stringify(hashes));
  else safeRemove(key);
}

function loadSentHashes(mapId: string): string[] {
  try {
    const parsed: unknown = JSON.parse(safeGet(`${SENT_PREFIX}${mapId}`) ?? '[]');
    return Array.isArray(parsed) ? parsed.filter((h): h is string => typeof h === 'string') : [];
  } catch {
    return [];
  }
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
      return { ...(parsed as PendingSaveEntry), sent: loadSentHashes(mapId) };
    }
    return null;
  } catch {
    return null;
  }
}

export function clearPending(mapId: string): void {
  safeRemove(`${PENDING_PREFIX}${mapId}`);
  safeRemove(`${SENT_PREFIX}${mapId}`);
}

export function listPendingEntries(): PendingSaveEntry[] {
  return listKeys(PENDING_PREFIX).flatMap((mapId) => loadPending(mapId) ?? []);
}

/** Returns false if the note could not be stored on this device. */
export function saveQuickNote({ id, text, createdAt }: QuickNote): boolean {
  return setMakingRoom(`${NOTE_PREFIX}${id}`, JSON.stringify({ id, text, createdAt }));
}

export function removeQuickNote(id: string): void {
  safeRemove(`${NOTE_PREFIX}${id}`);
}

/** The newest first. */
export function listQuickNotes(): QuickNote[] {
  return listKeys(NOTE_PREFIX)
    .flatMap((id): QuickNote[] => {
      try {
        const note = JSON.parse(safeGet(`${NOTE_PREFIX}${id}`) ?? '') as Partial<QuickNote>;
        if (note.id !== id || typeof note.text !== 'string') return [];
        return [{ id, text: note.text, createdAt: note.createdAt ?? new Date().toISOString() }];
      } catch {
        return [];
      }
    })
    .sort((a, b) => b.createdAt.localeCompare(a.createdAt));
}

export function saveOfflineCache(doc: MindmapDocument): void {
  const ids = [...listCachedMapIds().filter((id) => id !== doc.id), doc.id];
  while (ids.length > MAX_CACHED_MAPS) safeRemove(`${CACHE_PREFIX}${ids.shift()}`);
  setMakingRoom(`${CACHE_PREFIX}${doc.id}`, JSON.stringify(doc));
  safeSet(KEY_CACHE_ORDER, JSON.stringify(ids));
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

export function removeOfflineCache(mapId: string): void {
  safeRemove(`${CACHE_PREFIX}${mapId}`);
}

/** Colors and progress of each map, which the list of the server brings along now. */
export function removeOldEntries(): void {
  for (const id of listKeys('mindmap:meta:')) safeRemove(`mindmap:meta:${id}`);
}

export function saveMapView(mapId: string, view: MapView): void {
  safeSet(`${VIEW_PREFIX}${mapId}`, JSON.stringify(view));
}

export function loadMapView(mapId: string): MapView | null {
  try {
    const view = JSON.parse(safeGet(`${VIEW_PREFIX}${mapId}`) ?? 'null') as Partial<MapView> | null;
    if (!view) return null;
    const { camera } = view;
    const cameraIsValid =
      typeof camera?.nodeId === 'string' &&
      [camera.dx, camera.dy, camera.zoom].every((value) => Number.isFinite(value)) &&
      camera.zoom > 0;
    return {
      mode: view.mode === 'outline' ? 'outline' : 'mindmap',
      selectedId: typeof view.selectedId === 'string' ? view.selectedId : null,
      camera: cameraIsValid ? camera : null,
    };
  } catch {
    return null;
  }
}

/** null: the app was not left in a map. */
export function saveResume(point: ResumePoint | null): void {
  if (point) safeSet(KEY_RESUME, JSON.stringify(point));
  else safeRemove(KEY_RESUME);
}

export function loadResume(): ResumePoint | null {
  try {
    const point = JSON.parse(safeGet(KEY_RESUME) ?? 'null') as Partial<ResumePoint> | null;
    if (typeof point?.mapId !== 'string' || typeof point.at !== 'number') return null;
    return { mapId: point.mapId, at: point.at };
  } catch {
    return null;
  }
}

const NO_EXTRAS = { branchColors: [], taskDone: 0, taskTotal: 0, pinned: false };

/** The list of maps as the server had it last, null if it was never loaded. */
export function loadMapList(): MapSummary[] | null {
  try {
    const parsed: unknown = JSON.parse(safeGet(KEY_MAP_LIST) ?? 'null');
    if (!Array.isArray(parsed)) return null;
    // A list stored by an older version has only the first six fields
    return (parsed as MapSummary[]).map((map) => ({ ...NO_EXTRAS, ...map }));
  } catch {
    return null;
  }
}

export function saveMapList(maps: MapSummary[]): void {
  setMakingRoom(KEY_MAP_LIST, JSON.stringify(maps));
}

/** True if the map can be opened without the server. */
export function isOnDevice(mapId: string): boolean {
  return safeGet(`${CACHE_PREFIX}${mapId}`) !== null || safeGet(`${PENDING_PREFIX}${mapId}`) !== null;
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

/** Ids of the maps opened on this device, the last one first. */
export function loadOpenedMaps(): string[] {
  try {
    const parsed: unknown = JSON.parse(safeGet(KEY_OPENED) ?? 'null');
    if (Array.isArray(parsed)) return parsed.filter((id): id is string => typeof id === 'string');
  } catch {
    /* start with what is cached */
  }
  return listCachedMapIds().reverse();
}

export function saveOpenedMaps(ids: string[]): void {
  safeSet(KEY_OPENED, JSON.stringify(ids.slice(0, MAX_OPENED)));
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
