import { addChild, type MindmapDocument } from '@mindmap/core';
import { ApiConflictError, ApiError, type MapSummary } from '../api/client';
import { pickNextBranchColor } from '../utils/format';
import { QUICK_NOTES_ID, QUICK_NOTES_TITLE, isQuickNotesMap } from './mapList';

/** A note written without connection. */
export interface QuickNote {
  /** Becomes the id of its node, so that a note never arrives twice. */
  id: string;
  text: string;
  createdAt: string;
}

export interface QuickNotesApi {
  listMaps: () => Promise<MapSummary[]>;
  getMap: (id: string) => Promise<MindmapDocument>;
  createMap: (input: { id: string; title: string }) => Promise<MindmapDocument>;
  saveMap: (id: string, doc: MindmapDocument, expectedRevision: number) => Promise<MindmapDocument>;
}

const MAX_ATTEMPTS = 5;

/** Adds the notes that are not in the map yet as main branches, the oldest first. */
export function appendQuickNotes(doc: MindmapDocument, notes: QuickNote[]): MindmapDocument {
  const missing = notes
    .filter((note) => note.text.trim() && !doc.nodes[note.id])
    .sort((a, b) => a.createdAt.localeCompare(b.createdAt));
  let next = doc;
  for (const { id, text, createdAt } of missing) {
    const color = pickNextBranchColor(next);
    next = addChild(next, next.rootId, text.trim(), { id, color, now: createdAt }).doc;
  }
  return next === doc ? doc : { ...next, updatedAt: new Date().toISOString() };
}

/**
 * Adds the notes to the map „Schnellnotizen“ on the server and creates it if it is missing or in the
 * trash. Notes are only added, so a change made elsewhere is no conflict: the newer version is loaded
 * and gets them. Throws if they did not arrive.
 */
export async function deliverQuickNotes(
  notes: QuickNote[],
  api: QuickNotesApi,
): Promise<MindmapDocument> {
  for (let attempt = 1; ; attempt++) {
    try {
      const known = (await api.listMaps()).find(isQuickNotesMap);
      const doc = known
        ? await api.getMap(known.id)
        : await api.createMap({ id: QUICK_NOTES_ID, title: QUICK_NOTES_TITLE });
      const next = appendQuickNotes(doc, notes);
      return next === doc ? doc : await api.saveMap(doc.id, next, doc.revision);
    } catch (error) {
      // Changed, created or deleted elsewhere between two of the requests
      const changed =
        error instanceof ApiConflictError ||
        (error instanceof ApiError && [404, 409].includes(error.status));
      if (!changed || attempt === MAX_ATTEMPTS) throw error;
    }
  }
}
