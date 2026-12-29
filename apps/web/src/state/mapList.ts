import type { MindmapDocument } from '@mindmap/core';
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

export function summaryOf(doc: MindmapDocument): MapSummary {
  return {
    id: doc.id,
    title: doc.title,
    createdAt: doc.createdAt,
    updatedAt: doc.updatedAt,
    revision: doc.revision,
    nodeCount: Object.keys(doc.nodes).length,
  };
}

/** The list of the server with everything that is newer on this device. */
export function withWaitingMaps(maps: MapSummary[], waiting: WaitingMap[]): MapSummary[] {
  if (waiting.length === 0) return maps;
  const local = new Map(waiting.map(({ summary }) => [summary.id, summary]));
  return [...maps.filter((m) => !local.has(m.id)), ...local.values()].sort((a, b) =>
    b.updatedAt.localeCompare(a.updatedAt),
  );
}

/** 12 random characters. Random, because two devices without connection must not choose the same id. */
export function newMapId(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(12));
  return `m-${Array.from(bytes, (b) => (b % 36).toString(36)).join('')}`;
}
