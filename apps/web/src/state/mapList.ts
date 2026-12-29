import { summarizeDocument, type MindmapDocument } from '@mindmap/core';
import type { MapSummary } from '../api/client';

/** Why a list could not be loaded: no answer at all, or an error of the server. */
export type ListProblem = 'offline' | 'error';

/** A map with changes that are only on this device. */
export interface WaitingMap {
  summary: MapSummary;
  /** The server does not know this map at all. */
  isNew: boolean;
  /** The last attempt to send it failed. */
  stuck: boolean;
}

export const QUICK_NOTES_ID = 'schnellnotizen';
export const QUICK_NOTES_TITLE = 'Schnellnotizen';

export const isQuickNotesMap = (map: { id: string; title: string }): boolean =>
  map.id === QUICK_NOTES_ID || map.title.toLowerCase() === QUICK_NOTES_TITLE.toLowerCase();

export const summaryOf = (doc: MindmapDocument, pinned = false): MapSummary => ({
  ...summarizeDocument(doc),
  pinned,
});

/** The list of the server with everything that is newer on this device. */
export function withWaitingMaps(maps: MapSummary[], waiting: WaitingMap[]): MapSummary[] {
  if (waiting.length === 0) return maps;
  const pinned = new Set(maps.filter((m) => m.pinned).map((m) => m.id));
  const local = waiting.map(({ summary }) => ({ ...summary, pinned: pinned.has(summary.id) }));
  const localIds = new Set(local.map((m) => m.id));
  return [...maps.filter((m) => !localIds.has(m.id)), ...local].sort((a, b) =>
    b.updatedAt.localeCompare(a.updatedAt),
  );
}

const byTitle = new Intl.Collator('de', { numeric: true });
const alphabetical = (a: MapSummary, b: MapSummary): number =>
  byTitle.compare(a.title, b.title) || a.id.localeCompare(b.id);

/** With fewer maps the whole list is in view anyway. */
const MIN_FOR_RECENT = 6;
const MAX_RECENT = 5;

export interface MapSections {
  /** „Schnellnotizen“ first, then alphabetical. */
  pinned: MapSummary[];
  /** The last ones opened on this device that are not pinned. Changes only when a map is opened. */
  recent: MapSummary[];
  /** Every map, so that its rows stay where they are. */
  all: MapSummary[];
}

/** Sections of the lists (DESIGN.md §5.1, §6.1). Nothing in them depends on when a map was changed. */
export function mapSections(maps: MapSummary[], openedIds: string[]): MapSections {
  const all = [...maps].sort(alphabetical);
  const isPinned = (map: MapSummary) => map.pinned || isQuickNotesMap(map);
  const byId = new Map(maps.map((map) => [map.id, map]));
  const recent = openedIds.flatMap((id) => byId.get(id) ?? []).filter((map) => !isPinned(map));
  return {
    pinned: all
      .filter(isPinned)
      .sort((a, b) => Number(isQuickNotesMap(b)) - Number(isQuickNotesMap(a))),
    recent: maps.length < MIN_FOR_RECENT ? [] : recent.slice(0, MAX_RECENT),
    all,
  };
}

/** Maps whose title contains the text: first those that begin with it, then with a word that does. */
export function mapsByTitle(maps: MapSummary[], text: string): MapSummary[] {
  const wanted = text.trim().toLowerCase();
  if (!wanted) return [];
  const rank = ({ title }: MapSummary): number => {
    const lower = title.toLowerCase();
    if (lower.startsWith(wanted)) return 0;
    return lower.split(/[^\p{L}\p{N}]+/u).some((word) => word.startsWith(wanted)) ? 1 : 2;
  };
  return maps
    .filter(({ title }) => title.toLowerCase().includes(wanted))
    .sort((a, b) => rank(a) - rank(b) || alphabetical(a, b));
}

/**
 * Recent maps for Ctrl/Cmd+K when the query is empty (S3-05): up to 8 maps in open order,
 * with the previous map pre-selected so Ctrl/Cmd+K + Enter toggles between the last two maps.
 */
export function recentMapsForSwitcher(
  maps: MapSummary[],
  openedIds: string[],
  currentMapId: string | null,
  limit = 8,
): { maps: MapSummary[]; defaultIndex: number } {
  const byId = new Map(maps.map((m) => [m.id, m]));
  const result: MapSummary[] = [];
  const seen = new Set<string>();
  for (const id of openedIds) {
    const map = byId.get(id);
    if (map && !seen.has(id)) {
      seen.add(id);
      result.push(map);
      if (result.length >= limit) break;
    }
  }
  if (result.length < limit) {
    const rest = [...maps]
      .filter((m) => !seen.has(m.id))
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt) || alphabetical(a, b));
    for (const map of rest) {
      result.push(map);
      if (result.length >= limit) break;
    }
  }
  const defaultIndex =
    currentMapId && result[0]?.id === currentMapId && result.length >= 2 ? 1 : 0;
  return { maps: result, defaultIndex };
}

/** 12 random characters. Random, because two devices without connection must not choose the same id. */
export function newMapId(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(12));
  return `m-${Array.from(bytes, (b) => (b % 36).toString(36)).join('')}`;
}
