import type { MindmapDocument } from '@mindmap/core';
import type { PendingStore } from './mapSaver';
import { isCached, listKeys, safeGet, safeRemove, safeSet, setMakingRoom } from './storage';
import type { Tabs } from './tabs';

/** `mindmap:pending:<map>:<tab>`. Versions before tabs had their own copies stored `mindmap:pending:<map>`. */
const PENDING_PREFIX = 'mindmap:pending:';
/** Same ending. Kept apart from the pending entry because it changes without the document changing. */
const SENT_PREFIX = 'mindmap:sent:';
/** A tab that is really closed never asks for what was taken over from it. */
const KEEP_NOTES_MS = 30 * 24 * 60 * 60 * 1000;

export interface PendingSaveEntry {
  mapId: string;
  doc: MindmapDocument;
  expectedRevision: number;
  /** Of the version this is based on, see `SavedVersion`. Missing in entries of older versions of the app. */
  expectedCreatedAt?: string;
  savedLocallyAt: string;
  /** Created on this device, the server does not have it yet. */
  isNew?: boolean;
  /** Changes with every write, so nobody removes what somebody else has stored. */
  stamp?: string;
  /** Fingerprints of versions that were sent since the last confirmed save, see contentHash. */
  sent?: string[];
}

/** Takes the place of a copy that another tab has taken over, in case its tab was only asleep. */
interface TakenNote {
  taken: string | null;
  at: string;
}

const NOTE_START = '{"taken"';

/** What comes after the prefix. An id of a map has no colon. */
interface Place {
  mapId: string;
  /** null for a copy of an older version of the app. */
  tab: string | null;
}

const endingOf = ({ mapId, tab }: Place): string => (tab === null ? mapId : `${mapId}:${tab}`);

function listPlaces(): Place[] {
  return listKeys(PENDING_PREFIX).map((ending) => {
    const [mapId = '', tab = null] = ending.split(':');
    return { mapId, tab };
  });
}

/** True if the map can be opened without the server. */
export const isOnDevice = (mapId: string): boolean =>
  isCached(mapId) || listPlaces().some((place) => place.mapId === mapId);

function read(place: Place): Partial<PendingSaveEntry> & Partial<TakenNote> {
  try {
    const parsed: unknown = JSON.parse(safeGet(`${PENDING_PREFIX}${endingOf(place)}`) ?? '{}');
    return parsed && typeof parsed === 'object' ? parsed : {};
  } catch {
    return {};
  }
}

const isEntry = (value: Partial<PendingSaveEntry>): value is PendingSaveEntry =>
  Boolean(value.doc) && typeof value.expectedRevision === 'number' && typeof value.mapId === 'string';

/**
 * Changes that are not on the server yet, for each map and tab. Every tab only writes its own, so two tabs
 * never overwrite each other. What a closed tab has left behind goes to the next one that asks.
 */
export class PendingCopies implements PendingStore {
  constructor(private readonly tabs: Tabs) {}

  save(entry: PendingSaveEntry): boolean {
    const { sent, ...rest } = entry;
    const stored = setMakingRoom(`${PENDING_PREFIX}${this.own(entry.mapId)}`, JSON.stringify(rest));
    // They belong to the version that is stored: an older one must not pass for the successor of a newer one
    if (stored) this.saveSent(entry.mapId, sent ?? []);
    return stored;
  }

  saveSent(mapId: string, hashes: string[]): void {
    const key = `${SENT_PREFIX}${this.own(mapId)}`;
    if (hashes.length > 0) setMakingRoom(key, JSON.stringify(hashes));
    else safeRemove(key);
  }

  load(mapId: string): PendingSaveEntry | null {
    const entry = read({ mapId, tab: this.tabs.id });
    return isEntry(entry) ? { ...entry, sent: this.loadSent(mapId) } : null;
  }

  clear(mapId: string): void {
    safeRemove(`${PENDING_PREFIX}${this.own(mapId)}`);
    safeRemove(`${SENT_PREFIX}${this.own(mapId)}`);
  }

  list(): string[] {
    return listPlaces().flatMap(({ mapId, tab }) => (tab === this.tabs.id ? [mapId] : []));
  }

  hasOthers(mapId: string): boolean {
    return listPlaces().some(
      (place) => place.mapId === mapId && place.tab !== this.tabs.id && isEntry(read(place)),
    );
  }

  async takeOver(
    wants: (mapId: string) => boolean,
    onTaken: (mapId: string) => void,
    onNoRoom: (mapId: string) => void,
  ): Promise<void> {
    for (const ending of listKeys(SENT_PREFIX)) {
      // A tab that was asleep may have written these after its copy was taken over
      const copy = safeGet(`${PENDING_PREFIX}${ending}`);
      if (copy === null || copy.startsWith(NOTE_START)) safeRemove(`${SENT_PREFIX}${ending}`);
    }
    const others = listPlaces().flatMap((place) => {
      const savedAt = place.tab === this.tabs.id ? null : this.check(place);
      return savedAt === null ? [] : [{ place, savedAt }];
    });
    if (others.length === 0) return;
    const closed = await this.tabs.closed([...new Set(others.flatMap(({ place }) => place.tab ?? []))]);
    const abandoned = others.filter(({ place: { tab } }) => tab === null || closed.has(tab));
    if (abandoned.length === 0) return;
    // The oldest first, others may be based on it
    abandoned.sort((a, b) => a.savedAt.localeCompare(b.savedAt));
    await this.tabs.exclusively(() => {
      for (const { place } of abandoned) {
        if (!wants(place.mapId)) continue;
        const result = this.take(place);
        if (result === 'taken') onTaken(place.mapId);
        if (result === 'no room') onNoRoom(place.mapId);
      }
    });
  }

  wasTaken(mapId: string, stamp: string | null): boolean {
    const { taken } = read({ mapId, tab: this.tabs.id });
    return taken !== undefined && taken === stamp;
  }

  private own(mapId: string): string {
    return endingOf({ mapId, tab: this.tabs.id });
  }

  /** When the copy was stored, null if there is none. Clears up what nobody needs any more. */
  private check(place: Place): string | null {
    const found = read(place);
    if (isEntry(found)) return found.savedLocallyAt ?? '';
    if (found.at && Date.now() - Date.parse(found.at) > KEEP_NOTES_MS) safeRemove(`${PENDING_PREFIX}${endingOf(place)}`);
    return null;
  }

  /** Everything stays as it was if there is no room, or nothing to do because this tab has a copy itself. */
  private take(place: Place): 'taken' | 'no room' | null {
    const from = `${PENDING_PREFIX}${endingOf(place)}`;
    const sentFrom = `${SENT_PREFIX}${endingOf(place)}`;
    const to = `${PENDING_PREFIX}${this.own(place.mapId)}`;
    const raw = safeGet(from);
    // Another tab may have been faster
    if (raw === null || !isEntry(read(place)) || this.load(place.mapId)) return null;
    if (!safeSet(to, raw)) {
      // Only one of them fits
      safeRemove(from);
      if (!setMakingRoom(to, raw)) {
        safeSet(from, raw);
        return 'no room';
      }
    }
    const sent = safeGet(sentFrom);
    if (sent !== null) setMakingRoom(`${SENT_PREFIX}${this.own(place.mapId)}`, sent);
    else safeRemove(`${SENT_PREFIX}${this.own(place.mapId)}`);
    safeRemove(sentFrom);
    safeRemove(from);
    if (place.tab !== null) {
      const note: TakenNote = { taken: this.load(place.mapId)?.stamp ?? null, at: new Date().toISOString() };
      safeSet(from, JSON.stringify(note));
    }
    return 'taken';
  }

  private loadSent(mapId: string): string[] {
    try {
      const parsed: unknown = JSON.parse(safeGet(`${SENT_PREFIX}${this.own(mapId)}`) ?? '[]');
      return Array.isArray(parsed) ? parsed.filter((h): h is string => typeof h === 'string') : [];
    } catch {
      return [];
    }
  }
}
