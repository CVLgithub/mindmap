import type { MindmapDocument } from '@mindmap/core';
import { ApiConflictError, ApiError, ApiNetworkError } from '../api/client';
import { contentHash } from '../utils/contentHash';
import type { PendingSaveEntry } from './pendingCopies';

export type SaveStatus =
  | 'saved'
  | 'saving'
  /** Nothing is waiting, but the server could not be asked for a newer version. */
  | 'disconnected'
  /** Stored on this device, no connection. */
  | 'offline'
  /** Stored on this device, the server has an error. The next attempt follows. */
  | 'retrying'
  /** Neither on the server nor stored on this device, the browser storage is full. */
  | 'unsecured'
  /** The server rejects this version, trying again does not help. */
  | 'failed'
  /** The map no longer exists on the server. */
  | 'deleted'
  | 'conflict';

/** Why the last attempt to reach the server failed. */
type Problem = 'offline' | 'retrying' | 'failed' | 'deleted';

const NEEDS_DECISION: readonly SaveStatus[] = ['conflict', 'deleted', 'failed', 'unsecured'];

export const needsDecision = (status: SaveStatus): boolean => NEEDS_DECISION.includes(status);

/** A version on the server. `createdAt` tells apart maps that had the same id one after the other. */
export type SavedVersion = Pick<MindmapDocument, 'id' | 'revision' | 'createdAt'>;

export interface ConflictState {
  mapId: string;
  localDoc: MindmapDocument;
  serverDoc: MindmapDocument;
  expectedRevision: number;
  serverRevision: number;
}

export interface SaveState {
  mapId: string;
  status: SaveStatus;
  conflict: ConflictState | null;
  /** HTTP status if the server rejected the last version. */
  rejectedWith: number | null;
}

/** Local copies of changes that are not on the server yet. They survive a restart. Each tab has its own. */
export interface PendingStore {
  /** Returns false if there is no room for it. */
  save(entry: PendingSaveEntry): boolean;
  load(mapId: string): PendingSaveEntry | null;
  saveSent(mapId: string, hashes: string[]): void;
  clear(mapId: string): void;
  /** Ids of the maps with a copy. */
  list(): string[];
  /** True if another tab has a copy for this map, open or not. */
  hasOthers(mapId: string): boolean;
  /** Makes what closed tabs have left behind copies of this tab, at most one for each map. */
  takeOver(
    wants: (mapId: string) => boolean,
    onTaken: (mapId: string) => void,
    onNoRoom: (mapId: string) => void,
  ): Promise<void>;
  /** True if another tab took this copy, because this one did not seem to be open any more. */
  wasTaken(mapId: string, stamp: string | null): boolean;
}

export interface MapSaverOptions {
  save: (
    mapId: string,
    doc: MindmapDocument,
    expectedRevision: number,
    options: { keepalive: boolean; expectedCreatedAt?: string },
  ) => Promise<MindmapDocument>;
  /** Puts a map on the server that was created on this device. */
  create: (doc: MindmapDocument, options: { keepalive: boolean }) => Promise<MindmapDocument>;
  load: (mapId: string) => Promise<MindmapDocument>;
  store: PendingStore;
  /** `saved` is the server's answer if this change of state is a successful save. */
  onChange?: (state: SaveState, saved?: MindmapDocument) => void;
  /** False while the map must stay as it is on screen, because text is being edited. */
  mayReplace?: (mapId: string) => boolean;
  /** The newest version of this map is another one now: `unsent`, or that of the server if there is none. */
  onReplaced?: (mapId: string) => void;
}

interface Entry {
  mapId: string;
  /** Newest local version, null if nothing was changed since the map was loaded. */
  doc: MindmapDocument | null;
  /** Server revision the local version is based on. */
  revision: number;
  /** The same for `createdAt`, null if it is not known. */
  createdAt: string | null;
  /** The server does not have this map yet. */
  isNew: boolean;
  /** Counts local changes; the map is dirty while it is ahead of `syncedVersion`. */
  version: number;
  syncedVersion: number;
  /** Fingerprints of versions the server may have although no answer came back. */
  sent: string[];
  /** Marks our own local copy, see PendingSaveEntry.stamp. Belongs to `storedVersion`. */
  stamp: string | null;
  /** The version in the local copy, which is an older one if the newest did not fit. */
  storedVersion: number;
  sending: boolean;
  /** Everything up to this version goes out at once, without waiting for a pause in typing. */
  urgentVersion: number;
  /** Who waits for the end of sending. They get true if everything is on the server. */
  waiters: Array<(arrived: boolean) => void>;
  /** The page may disappear any moment, so what is sent from now on has to outlive it. */
  keepalive: boolean;
  problem: Problem | null;
  rejectedWith: number | null;
  /** The newest version is stored on this device. */
  stored: boolean;
  attempts: number;
  /** Once more for a deleted map, it may have been restored. */
  askAgain: boolean;
  conflict: { serverDoc: MindmapDocument; serverRevision: number } | null;
  /** The change has been waiting long enough to say so. */
  slow: boolean;
  dirtySince: number;
  /** When the newest version was made. */
  changedAt: number;
  sendTimer: ReturnType<typeof setTimeout> | null;
  slowTimer: ReturnType<typeof setTimeout> | null;
}

const SEND_DELAY_MS = 450;
const MAX_SEND_DELAY_MS = 2000;
/** Fast saves should not make the status flicker (DESIGN.md §8.1). */
const SLOW_AFTER_MS = 850;
const MAX_SENT_HASHES = 30;
const RETRY_DELAYS_MS = [2000, 5000, 15_000, 60_000];

/**
 * Brings local changes to the server, for the open map and for maps that were left or that still wait
 * from an earlier session. Rules: a change is stored locally before anything else, the local copy is
 * only removed once exactly this version is on the server, and a conflict is never resolved here.
 */
export class MapSaver {
  private readonly entries = new Map<string, Entry>();
  private takingOver: Promise<void> | null = null;
  /** A closed tab has left behind something that had to wait. */
  private hasLeftovers = false;
  /** Maps for which a closed tab has left behind something that does not fit into the storage. */
  private readonly withoutRoom = new Set<string>();

  constructor(private readonly options: MapSaverOptions) {}

  /** Call after loading a map without unsent changes, with the problem if it came from the local cache. */
  track(version: SavedVersion, problem: 'offline' | 'retrying' | null = null): void {
    const entry = this.entries.get(version.id);
    if (entry) this.stopTimers(entry);
    this.entries.set(version.id, {
      ...this.createEntry(version.id, version.revision),
      createdAt: version.createdAt,
      problem,
    });
  }

  /**
   * Takes over a map that was just created on this device and sends it right away. Its id has to be
   * random, so that no other device ever uses the same one.
   */
  create(doc: MindmapDocument): void {
    const entry = this.createEntry(doc.id, doc.revision);
    entry.isNew = true;
    this.entries.set(doc.id, entry);
    this.change(doc);
    this.send(entry);
  }

  change(doc: MindmapDocument): void {
    const entry = this.entry(doc.id) ?? this.createEntry(doc.id, doc.revision);
    this.entries.set(doc.id, entry);
    if (!isDirty(entry)) {
      entry.dirtySince = Date.now();
      this.noticeIfSlow(entry);
    }
    entry.doc = doc;
    entry.changedAt = Date.now();
    entry.version += 1;
    this.persist(entry);
    if (canSend(entry)) {
      const waited = Date.now() - entry.dirtySince;
      this.sendLater(entry, Math.max(0, Math.min(SEND_DELAY_MS, MAX_SEND_DELAY_MS - waited)));
    }
    this.notify(entry);
  }

  /**
   * Takes over measured sizes. What goes out anyway then has them instead of estimated ones, but they alone
   * are no reason to save: otherwise just opening a map would change it.
   */
  refine(doc: MindmapDocument): void {
    const entry = this.entries.get(doc.id);
    if (entry?.doc && isDirty(entry)) entry.doc = doc;
  }

  private noticeIfSlow(entry: Entry): void {
    if (entry.slowTimer !== null) clearTimeout(entry.slowTimer);
    entry.slowTimer = setTimeout(() => {
      entry.slow = true;
      this.notify(entry);
    }, SLOW_AFTER_MS);
  }

  /** Sends now and waits, also for what is changed meanwhile. Returns true if everything is on the server. */
  async flush(mapId: string): Promise<boolean> {
    const entry = this.entry(mapId);
    if (!entry) return true;
    return new Promise((resolve) => {
      entry.waiters.push(resolve);
      this.send(entry);
    });
  }

  /** The page may disappear any moment: start sending whatever is open. */
  flushAll(): void {
    for (const entry of this.entries.values()) this.send(entry, true);
  }

  /** On start, on return and when the connection is back: send everything that is still waiting. */
  resume(): void {
    for (const mapId of this.options.store.list()) this.entry(mapId);
    void this.takeOver();
    for (const entry of [...this.entries.values()]) {
      if (this.leaveToOther(entry)) continue;
      entry.attempts = 0;
      entry.askAgain = true;
      this.send(entry);
    }
  }

  /** True if it may take a moment until `unsent` knows everything, see `takeOver`. */
  mayTakeOver(mapId: string): boolean {
    return this.options.store.hasOthers(mapId);
  }

  /** True if `takeOver` has found changes for this map and had to leave them where they are. */
  hasNoRoomFor(mapId: string): boolean {
    return this.withoutRoom.has(mapId);
  }

  /** True if something a closed tab has left behind is still waiting for a map to be free, see `takeOver`. */
  get isHoldingBack(): boolean {
    return this.hasLeftovers;
  }

  /**
   * Takes over what closed tabs have left behind. A map that has unsent changes here comes later: there is one
   * version at a time, and each one either arrives or ends in a conflict.
   */
  takeOver(): Promise<void> {
    if (this.takingOver) return this.takingOver;
    this.hasLeftovers = false;
    this.withoutRoom.clear();
    this.takingOver = this.options.store
      .takeOver(
        (mapId) => {
          const entry = this.entries.get(mapId);
          const isFree = !(entry && (isDirty(entry) || entry.sending)) && this.mayReplace(mapId);
          if (!isFree) this.hasLeftovers = true;
          return isFree;
        },
        (mapId) => {
          const before = this.entries.get(mapId);
          if (before) this.stopTimers(before);
          this.entries.delete(mapId);
          const entry = this.entry(mapId);
          this.options.onReplaced?.(mapId);
          if (!entry) return;
          this.notify(entry);
          this.send(entry);
        },
        (mapId) => this.withoutRoom.add(mapId),
      )
      .finally(() => (this.takingOver = null));
    return this.takingOver;
  }

  /** Call when a map has no unsent changes any more, something may have waited for that. */
  private takeLeftovers(): void {
    if (!this.hasLeftovers) return;
    // One that is running may have decided already
    if (this.takingOver) void this.takingOver.then(() => this.takeLeftovers());
    else void this.takeOver();
  }

  /** This tab was asleep, and another one took over its changes and goes on with them. */
  private leaveToOther(entry: Entry): boolean {
    const isTaken =
      isDirty(entry) &&
      entry.storedVersion === entry.version &&
      !entry.sending &&
      this.options.store.wasTaken(entry.mapId, entry.stamp) &&
      this.mayReplace(entry.mapId);
    if (!isTaken) return false;
    this.stopTimers(entry);
    this.entries.delete(entry.mapId);
    this.options.store.clear(entry.mapId);
    this.options.onReplaced?.(entry.mapId);
    return true;
  }

  private mayReplace(mapId: string): boolean {
    return this.options.mayReplace?.(mapId) ?? true;
  }

  /** The newest local version if the server does not have it yet. */
  unsent(mapId: string): { doc: MindmapDocument } | null {
    const entry = this.entry(mapId);
    return entry?.doc && isDirty(entry) ? { doc: entry.doc } : null;
  }

  /** False if the map exists only on this device so far. */
  isOnServer(mapId: string): boolean {
    return !this.entry(mapId)?.isNew;
  }

  state(mapId: string): SaveState {
    const entry = this.entries.get(mapId);
    if (!entry) return { mapId, status: 'saved', conflict: null, rejectedWith: null };
    const conflict: ConflictState | null =
      entry.conflict && entry.doc
        ? {
            mapId,
            localDoc: entry.doc,
            expectedRevision: entry.revision,
            ...entry.conflict,
          }
        : null;
    return { mapId, status: this.status(entry), conflict, rejectedWith: entry.rejectedWith };
  }

  /** Maps with changes that are only on this device. */
  waiting(): Array<{ doc: MindmapDocument; isNew: boolean; stuck: boolean }> {
    return [...this.entries.values()].flatMap((entry) =>
      entry.doc && isDirty(entry)
        ? [{ doc: entry.doc, isNew: entry.isNew, stuck: this.isStuck(entry) }]
        : [],
    );
  }

  /** Maps whose changes will not reach the server without a decision of the user. */
  waitingForDecision(): Array<{ state: SaveState; doc: MindmapDocument }> {
    return [...this.entries.values()].flatMap((entry) => {
      const state = this.state(entry.mapId);
      return entry.doc && needsDecision(state.status) ? [{ state, doc: entry.doc }] : [];
    });
  }

  /** True while closing the page would lose changes. */
  hasUnsecured(): boolean {
    return [...this.entries.values()].some((entry) => isDirty(entry) && !entry.stored);
  }

  /**
   * Loads the other side of a conflict again. Returns true if it has changed since, throws if it cannot
   * be loaded. A map that was deleted in the meantime is no conflict any more.
   */
  async refreshConflict(mapId: string): Promise<boolean> {
    const entry = this.entry(mapId);
    const known = entry?.conflict;
    if (!entry || !known) return false;
    let serverDoc: MindmapDocument;
    try {
      serverDoc = await this.options.load(mapId);
    } catch (error) {
      if (problemOf(error) !== 'deleted') throw error;
      if (entry.conflict !== known) return true;
      entry.conflict = null;
      entry.problem = 'deleted';
      this.notify(entry);
      return true;
    }
    if (entry.conflict !== known) return true;
    const isSame = serverDoc.revision === known.serverRevision && serverDoc.createdAt === known.serverDoc.createdAt;
    if (isSame) return false;
    entry.conflict = { serverDoc, serverRevision: serverDoc.revision };
    this.notify(entry);
    return true;
  }

  /** Solves a conflict in favour of this device. Returns false if it could not be saved. */
  async keepLocal(mapId: string): Promise<boolean> {
    const entry = this.entry(mapId);
    if (!entry?.conflict) return false;
    basedOn(entry, entry.conflict.serverDoc);
    entry.conflict = null;
    this.persist(entry);
    return this.flush(mapId);
  }

  /** Drops unsent changes. Only for decisions of the user. */
  discard(mapId: string): void {
    const entry = this.entries.get(mapId);
    if (entry) this.stopTimers(entry);
    this.entries.delete(mapId);
    this.options.store.clear(mapId);
    this.takeLeftovers();
  }

  private createEntry(mapId: string, revision: number): Entry {
    return {
      mapId,
      doc: null,
      revision,
      createdAt: null,
      isNew: false,
      version: 0,
      syncedVersion: 0,
      sent: [],
      stamp: null,
      storedVersion: 0,
      sending: false,
      urgentVersion: 0,
      waiters: [],
      keepalive: false,
      problem: null,
      rejectedWith: null,
      stored: true,
      attempts: 0,
      askAgain: false,
      conflict: null,
      slow: false,
      dirtySince: 0,
      changedAt: 0,
      sendTimer: null,
      slowTimer: null,
    };
  }

  /** From memory, otherwise from the local copy of this tab. */
  private entry(mapId: string): Entry | null {
    const known = this.entries.get(mapId);
    if (known) return known;
    const stored = this.options.store.load(mapId);
    if (!stored) return null;
    const entry = this.createEntry(mapId, stored.expectedRevision);
    entry.createdAt = stored.expectedCreatedAt ?? null;
    entry.doc = stored.doc;
    entry.version = 1;
    entry.isNew = stored.isNew ?? false;
    entry.stamp = stored.stamp ?? null;
    entry.storedVersion = 1;
    entry.sent = stored.sent ?? [];
    entry.slow = true;
    this.entries.set(mapId, entry);
    return entry;
  }

  private status(entry: Entry): SaveStatus {
    if (entry.conflict) return 'conflict';
    if (entry.problem === 'deleted' || entry.problem === 'failed') return entry.problem;
    if (entry.problem && !isDirty(entry)) return 'disconnected';
    if (entry.problem) return entry.stored ? entry.problem : 'unsecured';
    return isDirty(entry) && entry.slow ? 'saving' : 'saved';
  }

  /** False once the entry was discarded or replaced while sending. */
  private isCurrent(entry: Entry): boolean {
    return this.entries.get(entry.mapId) === entry;
  }

  private isStuck(entry: Entry): boolean {
    return entry.problem !== null || entry.conflict !== null;
  }

  private notify(entry: Entry, saved?: MindmapDocument): void {
    // An entry that was discarded or replaced while sending no longer speaks for its map
    if (!this.isCurrent(entry)) return;
    this.options.onChange?.(this.state(entry.mapId), saved);
  }

  /** If there is no room, the last copy that did fit stays: an older version is better than nothing. */
  private persist(entry: Entry): void {
    if (!entry.doc) return;
    const stamp = Math.random().toString(36).slice(2);
    entry.stored = this.options.store.save({
      mapId: entry.mapId,
      doc: entry.doc,
      expectedRevision: entry.revision,
      ...(entry.createdAt ? { expectedCreatedAt: entry.createdAt } : {}),
      ...(entry.isNew ? { isNew: true } : {}),
      savedLocallyAt: new Date().toISOString(),
      stamp,
      sent: entry.sent,
    });
    if (!entry.stored) return;
    entry.stamp = stamp;
    entry.storedVersion = entry.version;
  }

  /** Removes the local copy, unless it is no longer ours. */
  private clearStored(entry: Entry): void {
    const stored = this.options.store.load(entry.mapId);
    // Older versions of the app stored no stamp
    if (!stored || (stored.stamp ?? null) === entry.stamp) this.options.store.clear(entry.mapId);
  }

  private sendLater(entry: Entry, delay: number): void {
    if (entry.sendTimer !== null) clearTimeout(entry.sendTimer);
    entry.sendTimer = setTimeout(() => {
      entry.sendTimer = null;
      // Otherwise `waitForPause` decides once the answer is there
      if (!entry.sending) void this.sendAll(entry);
    }, delay);
  }

  /** Sends at once. Never runs twice for one map. */
  private send(entry: Entry, keepalive = false): void {
    entry.urgentVersion = entry.version;
    // Also counts for what follows an upload that is already running
    entry.keepalive ||= keepalive;
    if (!entry.sending) void this.sendAll(entry);
  }

  private async sendAll(entry: Entry): Promise<void> {
    entry.sending = true;
    try {
      await this.sendVersions(entry);
    } finally {
      entry.sending = false;
      entry.keepalive = false;
      const { waiters } = entry;
      entry.waiters = [];
      const arrived = !isDirty(entry);
      for (const done of waiters) done(arrived);
      if (arrived) this.takeLeftovers();
    }
  }

  /**
   * After a confirmed version. Changes made since then wait for a pause in typing as always, unless somebody
   * waits for them. Without this, one save follows the other for as long as somebody types.
   */
  private waitForPause(entry: Entry): boolean {
    const pause = SEND_DELAY_MS - (Date.now() - entry.changedAt);
    const isUrgent = entry.waiters.length > 0 || entry.urgentVersion > entry.syncedVersion;
    if (!isDirty(entry) || isUrgent || pause <= 0) return false;
    this.sendLater(entry, pause);
    return true;
  }

  /** Until the newest version has arrived, an attempt fails or what is left can wait. */
  private async sendVersions(entry: Entry): Promise<void> {
    if (isDirty(entry) && !entry.stored && !canSend(entry)) {
      // It stays here for now, and there may be room again. Otherwise `fail` takes care of that
      this.persist(entry);
      this.notify(entry);
    }
    while (entry.doc && isDirty(entry) && canSend(entry)) {
      if (entry.sendTimer !== null) clearTimeout(entry.sendTimer);
      entry.sendTimer = null;
      entry.askAgain = false;
      const { doc, version, keepalive } = entry;
      const hash = contentHash(doc);
      if (!entry.sent.includes(hash)) {
        entry.sent = [...entry.sent, hash].slice(-MAX_SENT_HASHES);
        // An older copy must never be taken for the successor of this version
        if (entry.storedVersion === version) this.options.store.saveSent(entry.mapId, entry.sent);
      }
      try {
        const saved = entry.isNew
          ? await this.options.create(doc, { keepalive })
          : await this.options.save(entry.mapId, doc, entry.revision, {
              keepalive,
              ...(entry.createdAt ? { expectedCreatedAt: entry.createdAt } : {}),
            });
        if (!this.isCurrent(entry)) return;
        const isValid =
          saved.id === entry.mapId &&
          Number.isInteger(saved.revision) &&
          (entry.isNew ? saved.revision >= 1 : saved.revision > entry.revision);
        if (!isValid) {
          throw new ApiError(200, 'unexpected_answer', 'Die Antwort des Servers passt nicht zur Mindmap.');
        }
        this.confirm(entry, version, saved);
        if (!this.isCurrent(entry) || this.waitForPause(entry)) return;
      } catch (caught) {
        const error = isAlreadyThere(entry, caught) ? await this.findExisting(entry) : caught;
        if (!this.isCurrent(entry)) return;
        if (error === null) continue;
        if (error instanceof ApiConflictError) {
          // The answer to an earlier attempt may have been lost: then the server has our own version
          const serverHash = contentHash(error.serverMap);
          if (serverHash === hash) {
            this.confirm(entry, version, error.serverMap);
            if (!this.isCurrent(entry) || this.waitForPause(entry)) return;
            continue;
          }
          if (entry.sent.includes(serverHash)) {
            basedOn(entry, error.serverMap);
            entry.sent = [];
            entry.problem = null;
            this.persist(entry);
            continue;
          }
        }
        this.fail(entry, error);
        // Somebody came back while this was on its way, and the map may be there again by now
        if (entry.problem === 'deleted' && entry.askAgain) continue;
        return;
      }
    }
  }

  /**
   * The answer to creating the map was lost. Untouched since, it is certainly our own version, because
   * the id comes from this device: null, and newer changes go out as usual.
   */
  private async findExisting(entry: Entry): Promise<unknown> {
    try {
      const existing = await this.options.load(entry.mapId);
      if (!this.isCurrent(entry)) return null;
      entry.isNew = false;
      basedOn(entry, existing);
      this.persist(entry);
      return existing.revision === 1
        ? null
        : new ApiConflictError(existing, existing.revision, entry.revision);
    } catch (error) {
      return error;
    }
  }

  private confirm(entry: Entry, version: number, saved: MindmapDocument): void {
    entry.isNew = false;
    basedOn(entry, saved);
    entry.syncedVersion = version;
    entry.sent = [];
    entry.problem = null;
    entry.rejectedWith = null;
    entry.attempts = 0;
    if (isDirty(entry)) {
      entry.dirtySince = Date.now();
      // What is left is newer than the change the clock was started for
      if (!entry.slow) this.noticeIfSlow(entry);
      this.persist(entry);
      if (!entry.stored && entry.storedVersion <= version) {
        // The server has something newer than this copy, so it only takes up room
        this.clearStored(entry);
        this.persist(entry);
      }
    } else {
      this.stopTimers(entry);
      entry.slow = false;
      this.clearStored(entry);
    }
    this.notify(entry, saved);
  }

  private fail(entry: Entry, error: unknown): void {
    if (error instanceof ApiConflictError) {
      entry.conflict = { serverDoc: error.serverMap, serverRevision: error.serverRevision };
      entry.problem = null;
    } else {
      entry.problem = problemOf(error);
      entry.rejectedWith = entry.problem === 'failed' ? (error as ApiError).status : null;
    }
    // There may be room again since the last attempt
    if (!entry.stored) this.persist(entry);
    if (entry.problem === 'offline' || entry.problem === 'retrying') {
      const delay = RETRY_DELAYS_MS[Math.min(entry.attempts, RETRY_DELAYS_MS.length - 1)]!;
      entry.attempts += 1;
      this.sendLater(entry, delay);
    }
    this.notify(entry);
  }

  private stopTimers(entry: Entry): void {
    if (entry.sendTimer !== null) clearTimeout(entry.sendTimer);
    if (entry.slowTimer !== null) clearTimeout(entry.slowTimer);
    entry.sendTimer = null;
    entry.slowTimer = null;
  }
}

function basedOn(entry: Entry, version: SavedVersion): void {
  entry.revision = version.revision;
  entry.createdAt = version.createdAt;
}

const isAlreadyThere = (entry: Entry, error: unknown): boolean =>
  entry.isNew && error instanceof ApiError && error.code === 'already_exists';

/** After a conflict every attempt has the same result, and for a deleted map until somebody restores it. */
function canSend(entry: Entry): boolean {
  return !entry.conflict && (entry.problem !== 'deleted' || entry.askAgain);
}

function problemOf(error: unknown): Problem {
  if (error instanceof ApiNetworkError) return error.status === null ? 'offline' : 'retrying';
  if (error instanceof ApiError) {
    if (error.status === 404 && error.code === 'not_found') return 'deleted';
    if ([400, 413, 422].includes(error.status)) return 'failed';
  }
  return 'retrying';
}

function isDirty(entry: Entry): boolean {
  return entry.version !== entry.syncedVersion;
}
