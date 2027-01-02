import { useCallback, useEffect, useRef, useState } from 'react';
import {
  HistoryStack,
  addChild,
  addCrossLink,
  addSibling,
  computeLayout,
  createMindmap,
  deleteNode,
  duplicateSubtree,
  moveNode,
  removeCrossLink,
  pickNextBranchColor,
  renameMap,
  renameNode,
  reorderSibling,
  resetLayout,
  resetNodePosition,
  setNodeColor,
  setNodeNote,
  setNodePosition,
  setNodeSizes,
  toggleCollapse,
  toggleNodeTask,
  toggleTaskChecked,
  updateCrossLink,
  validateCrossLinkReconnect,
  type CrossLinkEnd,
  type CrossLinkReconnectValidation,
  type MindmapDocument,
  type NodeColorId,
  type PaperlessLink,
  type Point,
  type Size,
  type TextLine,
} from '@mindmap/core';
import {
  ApiError,
  ApiNetworkError,
  createMap,
  deleteMap,
  getMap,
  saveMap,
} from '../api/client';
import {
  loadOfflineCache,
  removeOfflineCache,
  saveOfflineCache,
} from './storage';
import { MapSaver, type ConflictState, type SavedVersion, type SaveState, type SaveStatus } from './mapSaver';
import { newMapId, summaryOf, type WaitingMap } from './mapList';
import { applyNodeText, continueTyping, endTyping, openEdit, type OpenEdit, type TypingStep } from './nodeText';
import { PendingCopies } from './pendingCopies';
import { OpenDrafts, valueOf, withDraft, type OpenDraft } from './openDrafts';
import { getTabs } from './tabs';
import { removeAttachment } from './attachments';
import { restoreBranch } from './restoreBranch';
import { expandAncestors, nodeAfterDelete } from './treeSelection';
import { contentHash } from '../utils/contentHash';
import { errorText, UserError } from '../utils/errorText';
import { formatDayMonth } from '../utils/format';
import { insertPastedLines } from '../utils/pasteText';

export type { ConflictState, SaveStatus } from './mapSaver';

export interface SessionCallbacks {
  onMapSaved?: (doc: MindmapDocument) => void;
  onMapCreated?: (doc: MindmapDocument) => void;
  onOnlineRecovered?: () => void;
  /** The user changed the open document, or another one was opened. */
  onDocumentChange?: () => void;
  /** The open document was replaced by a newer version from the server. */
  onNewerLoaded?: (loaded: MindmapDocument) => void;
  /** While text is being edited, the open document is not replaced but checked again afterwards. */
  isEditing?: () => boolean;
  /** The page is about to be hidden or closed: last chance to hand over an open draft. */
  onHide?: () => void;
  /**
   * Text from a field that was open when the app crashed, and that has no place in its map any more. Returns
   * false if it could not be kept elsewhere, it is offered again then.
   */
  onDraftWithoutPlace?: (text: string) => boolean;
  /** A closed tab has changes for the opened map that do not fit into the full browser storage a second time. */
  onLeftBehind?: () => void;
}

/** Both, because a map that was deleted and created again may have the same id and revision. */
type KnownVersion = Pick<MindmapDocument, 'revision' | 'updatedAt'>;

const isSameVersion = (a: KnownVersion, b: KnownVersion | undefined): boolean =>
  a.revision === b?.revision && a.updatedAt === b.updatedAt;

export interface OpenMapOptions {
  preloaded?: MindmapDocument;
  /** What the server had last, as far as known. A local copy of it is shown right away. */
  known?: KnownVersion;
  /** The map is opened for this node, so a version without it is of no use. */
  nodeId?: string;
}

/** A map, open or not, whose changes need a decision. */
export interface MapNeedingDecision {
  mapId: string;
  title: string;
  status: SaveStatus;
  rejectedWith: number | null;
}

/** Why the page of a map is empty. */
export interface LoadError {
  mapId: string;
  /** The server does not have this map any more. */
  gone: boolean;
  text: string;
}

/** A step of undo or redo. */
export interface HistoryStep {
  before: MindmapDocument;
  after: MindmapDocument;
}

const OTHER_CHANGED_MESSAGE =
  'Die andere Fassung wurde gerade noch geändert. Bitte noch einmal wählen.';

const GONE_TEXT = 'Diese Mindmap gibt es nicht mehr. Vielleicht liegt sie im Papierkorb.';

/** How often an open map is compared with the server while the window is visible (DESIGN.md §8.1). */
const CHECK_EVERY_MS = 60_000;
/** Shortest time between two checks, when the window gets the focus again and again. */
const CHECK_PAUSE_MS = 5000;
/** How often to look whether the text field was left, if a check had to wait for that. */
const CHECK_AFTER_EDITING_MS = 500;

const isGone = (err: unknown): boolean => err instanceof ApiError && err.status === 404;

const connectionProblem = (err: unknown): 'offline' | 'retrying' =>
  err instanceof ApiNetworkError && err.status === null ? 'offline' : 'retrying';

const keepIfEqual = <T,>(prev: T, next: T): T =>
  JSON.stringify(prev) === JSON.stringify(next) ? prev : next;

/**
 * Takes over the sizes measured here. Nodes on screen are only measured again if they change, so sizes
 * from another device with slightly different fonts would stay and move everything a little.
 */
function withMeasuredSizes(next: MindmapDocument, shown: MindmapDocument): MindmapDocument {
  const nodes = Object.fromEntries(
    Object.values(next.nodes).map((node) => [
      node.id,
      { ...node, size: shown.nodes[node.id]?.size ?? node.size },
    ]),
  );
  return { ...next, nodes };
}

export function useMindmapSession(callbacks: SessionCallbacks) {
  const [doc, setDoc] = useState<MindmapDocument | null>(null);
  /** The map being loaded; the previous one stays on screen until then. */
  const [openingMapId, setOpeningMapId] = useState<string | null>(null);
  const [loadError, setLoadError] = useState<LoadError | null>(null);
  const [saveStatus, setSaveStatus] = useState<SaveStatus>('saved');
  const [lastSavedAt, setLastSavedAt] = useState<string | null>(null);
  const [conflict, setConflict] = useState<ConflictState | null>(null);
  const [conflictDialogOpen, setConflictDialogOpen] = useState<boolean>(false);
  const [needingDecision, setNeedingDecision] = useState<MapNeedingDecision[]>([]);
  const [waitingMaps, setWaitingMaps] = useState<WaitingMap[]>([]);
  const [canUndo, setCanUndo] = useState<boolean>(false);
  const [canRedo, setCanRedo] = useState<boolean>(false);
  const [undoActionName, setUndoActionName] = useState<string | null>(null);
  const [redoActionName, setRedoActionName] = useState<string | null>(null);

  const historyRef = useRef<HistoryStack<MindmapDocument> | null>(null);
  const latestDocRef = useRef<MindmapDocument | null>(null);
  const openEditRef = useRef<OpenEdit | null>(null);
  const typingRef = useRef<TypingStep | null>(null);
  const expectedRevisionRef = useRef<number>(1);
  /** What the server had when the open map was loaded or saved last. The time in the document itself is ours. */
  const serverVersionRef = useRef<SavedVersion & KnownVersion>({ id: '', revision: 1, createdAt: '', updatedAt: '' });
  const openTokenRef = useRef<number>(0);
  const saveStatusRef = useRef<SaveStatus>('saved');
  const callbacksRef = useRef<SessionCallbacks>(callbacks);

  callbacksRef.current = callbacks;

  const syncUndoFlags = useCallback(() => {
    const h = historyRef.current;
    setCanUndo(Boolean(h && h.canUndo));
    setCanRedo(Boolean(h && h.canRedo));
    setUndoActionName(h?.undoActionName ?? null);
    setRedoActionName(h?.redoActionName ?? null);
  }, []);

  const showSaveState = useCallback((state: SaveState) => {
    saveStatusRef.current = state.status;
    setSaveStatus(state.status);
    setConflict(state.conflict);
    if (!state.conflict) setConflictDialogOpen(false);
  }, []);

  const saverRef = useRef<MapSaver | null>(null);
  const refreshUnsent = useCallback(() => {
    const next = saverRef.current!.waitingForDecision().map(({ state, doc: local }) => ({
      mapId: state.mapId,
      title: local.title,
      status: state.status,
      rejectedWith: state.rejectedWith,
    }));
    setNeedingDecision((prev) => keepIfEqual(prev, next));
    const waiting = saverRef.current!.waiting().map(({ doc: local, isNew, stuck }) => ({
      summary: summaryOf(local),
      isNew,
      stuck,
    }));
    setWaitingMaps((prev) => keepIfEqual(prev, waiting));
  }, []);

  const [drafts] = useState(() => new OpenDrafts(getTabs()));
  /** The map has the text of a field that was left. Once it is stored, nobody needs the draft any more. */
  const clearDrafts = useCallback(() => {
    if (!saverRef.current!.hasUnsecured()) drafts.clearFinished();
  }, [drafts]);

  const handleSaveState = (state: SaveState, saved?: MindmapDocument) => {
    refreshUnsent();
    clearDrafts();
    if (saved) {
      saveOfflineCache(saved);
      callbacksRef.current.onMapSaved?.(saved);
    }

    // Maps that were left are still being sent, but only the open one shows its status
    const current = latestDocRef.current;
    if (current?.id !== state.mapId) return;

    if (saved) {
      expectedRevisionRef.current = saved.revision;
      serverVersionRef.current = saved;
      setLastSavedAt(saved.updatedAt);
      const next: MindmapDocument = {
        ...current,
        revision: saved.revision,
        updatedAt: state.status === 'saved' ? saved.updatedAt : current.updatedAt,
      };
      latestDocRef.current = next;
      historyRef.current?.replacePresent(next);
      setDoc(next);
    }

    const before = saveStatusRef.current;
    showSaveState(state);
    if (state.status === 'saved' && (before === 'offline' || before === 'retrying')) {
      callbacksRef.current.onOnlineRecovered?.();
    }
  };
  const handleSaveStateRef = useRef(handleSaveState);
  handleSaveStateRef.current = handleSaveState;

  /**
   * Stores what is being typed, without the map, which can be large. It gets the text when the field is left.
   * Returns false if there is no room for it.
   */
  const keepDraft = useCallback(
    (field: OpenDraft['field'], nodeId: string | null, text: string): boolean => {
      const current = latestDocRef.current;
      const before = current && valueOf(current, { field, nodeId });
      if (!current || before === null) return true;
      return drafts.keep({ mapId: current.id, field, nodeId, before, text });
    },
    [drafts],
  );

  /** Call when the text of the field is in the map. */
  const finishDraft = useCallback(() => {
    drafts.finish();
    clearDrafts();
  }, [clearDrafts, drafts]);

  const recoverDraftsRef = useRef<() => Promise<void>>(async () => {});
  const onReplacedRef = useRef<(mapId: string) => void>(() => {});
  const [saver] = useState(
    () =>
      new MapSaver({
        save: saveMap,
        create: (created, options) =>
          createMap({ id: created.id, title: created.title, map: created }, options),
        load: getMap,
        store: new PendingCopies(getTabs()),
        onChange: (state, saved) => handleSaveStateRef.current(state, saved),
        mayReplace: (mapId) => latestDocRef.current?.id !== mapId || !callbacksRef.current.isEditing?.(),
        onReplaced: (mapId) => onReplacedRef.current(mapId),
      }),
  );

  saverRef.current = saver;

  // Changes left behind by an earlier session go out on start, on return and with the connection.
  useEffect(() => {
    const send = () => {
      saver.resume();
      void recoverDraftsRef.current();
    };
    const hide = () => {
      callbacksRef.current.onHide?.();
      finishDraft();
      saver.flushAll();
    };
    // The browser asks before leaving; nothing else can keep changes that fit nowhere
    const onBeforeUnload = (e: BeforeUnloadEvent) => {
      if (saver.hasUnsecured()) e.preventDefault();
    };
    const onVisibility = () => (document.visibilityState === 'hidden' ? hide() : send());
    const onPageShow = (e: PageTransitionEvent) => e.persisted && send();
    send();
    refreshUnsent();
    window.addEventListener('online', send);
    window.addEventListener('pageshow', onPageShow);
    window.addEventListener('pagehide', hide);
    window.addEventListener('beforeunload', onBeforeUnload);
    document.addEventListener('visibilitychange', onVisibility);
    return () => {
      window.removeEventListener('online', send);
      window.removeEventListener('pageshow', onPageShow);
      window.removeEventListener('pagehide', hide);
      window.removeEventListener('beforeunload', onBeforeUnload);
      document.removeEventListener('visibilitychange', onVisibility);
    };
  }, [finishDraft, refreshUnsent, saver]);

  const loadDocumentIntoSession = useCallback(
    (loaded: MindmapDocument) => {
      const laidOut = computeLayout(loaded);
      historyRef.current = new HistoryStack<MindmapDocument>(laidOut);
      latestDocRef.current = laidOut;
      openEditRef.current = null;
      expectedRevisionRef.current = loaded.revision;
      serverVersionRef.current = loaded;
      setDoc(laidOut);
      setLastSavedAt(laidOut.updatedAt);
      syncUndoFlags();
      // The copy stands for this revision of the server, so it must not contain unsent changes
      if (!saver.unsent(loaded.id)) saveOfflineCache(laidOut);
      showSaveState(saver.state(loaded.id));
      setOpeningMapId(null);
      callbacksRef.current.onDocumentChange?.();
    },
    [saver, showSaveState, syncUndoFlags],
  );

  /** Nothing is lost by this, unsent changes stay with the saver. */
  const dropDocument = useCallback(() => {
    latestDocRef.current = null;
    historyRef.current = null;
    setDoc(null);
    setOpeningMapId(null);
    showSaveState({ mapId: '', status: 'saved', conflict: null, rejectedWith: null });
    setCanUndo(false);
    setCanRedo(false);
  }, [showSaveState]);

  const lastCheckRef = useRef(0);
  const checkTimerRef = useRef<number | null>(null);
  const checkLaterRef = useRef<(delay: number) => void>(() => {});

  /**
   * Compares the map on screen with the server. It is only replaced as long as nothing was changed, and
   * never while text is being edited. If the text leads to a change, saving it reports the conflict.
   */
  const refreshOpenMap = useCallback(async () => {
    const shown = latestDocRef.current;
    // A map that is only on this device would look like a deleted one. Saving compares anyway
    if (!shown || !saver.isOnServer(shown.id) || saver.unsent(shown.id)) return;
    const token = openTokenRef.current;
    const untouched = () =>
      token === openTokenRef.current &&
      latestDocRef.current?.id === shown.id &&
      latestDocRef.current.revision === shown.revision &&
      !saver.unsent(shown.id);
    const isEditing = () => {
      const editing = callbacksRef.current.isEditing?.() ?? false;
      if (editing) checkLaterRef.current(CHECK_AFTER_EDITING_MS);
      return editing;
    };
    if (isEditing()) return;
    lastCheckRef.current = Date.now();
    try {
      const serverDoc = await getMap(shown.id);
      if (!untouched()) return;
      if (isSameVersion(serverDoc, serverVersionRef.current)) {
        if (saver.state(shown.id).status !== 'saved') {
          saver.track(serverDoc);
          showSaveState(saver.state(shown.id));
        }
        return;
      }
      if (isEditing()) return;
      saver.track(serverDoc);
      loadDocumentIntoSession(withMeasuredSizes(serverDoc, latestDocRef.current!));
      callbacksRef.current.onNewerLoaded?.(serverDoc);
    } catch (err) {
      if (!untouched()) return;
      if (isGone(err)) {
        if (isEditing()) return;
        dropDocument();
        setLoadError({ mapId: shown.id, gone: true, text: GONE_TEXT });
      } else {
        saver.track(serverVersionRef.current, connectionProblem(err));
        showSaveState(saver.state(shown.id));
      }
    }
  }, [dropDocument, loadDocumentIntoSession, saver, showSaveState]);

  // Another device may have changed the open map: look when the user comes back, and now and then
  useEffect(() => {
    const checkLater = (delay: number) => {
      checkTimerRef.current ??= window.setTimeout(() => {
        checkTimerRef.current = null;
        void refreshOpenMap();
      }, delay);
    };
    checkLaterRef.current = checkLater;
    const check = () => {
      if (document.visibilityState === 'hidden') return;
      checkLater(Math.max(0, lastCheckRef.current + CHECK_PAUSE_MS - Date.now()));
    };
    const interval = window.setInterval(check, CHECK_EVERY_MS);
    window.addEventListener('focus', check);
    window.addEventListener('online', check);
    document.addEventListener('visibilitychange', check);
    return () => {
      window.clearInterval(interval);
      if (checkTimerRef.current !== null) window.clearTimeout(checkTimerRef.current);
      checkTimerRef.current = null;
      window.removeEventListener('focus', check);
      window.removeEventListener('online', check);
      document.removeEventListener('visibilitychange', check);
    };
  }, [refreshOpenMap]);

  const openMap = useCallback(
    async (mapId: string, options: OpenMapOptions = {}): Promise<MindmapDocument | null> => {
      const { preloaded, known, nodeId } = options;
      const token = ++openTokenRef.current;
      const shown = latestDocRef.current;
      setOpeningMapId(null);
      setLoadError(null);
      setConflictDialogOpen(false);
      const usable = (candidate: MindmapDocument) => !nodeId || Boolean(candidate.nodes[nodeId]);

      // Coming back to the map on screen keeps it, with its undo steps
      if (!preloaded && shown?.id === mapId && usable(shown)) {
        void saver.flush(mapId);
        void refreshOpenMap();
        return shown;
      }
      if (shown && shown.id !== mapId) void saver.flush(shown.id);

      // Unsent changes come first, also while they are being sent right now. If the map was changed
      // elsewhere in the meantime, sending them reports the conflict.
      const openUnsent = (): MindmapDocument | null => {
        const unsent = saver.unsent(mapId);
        if (!unsent) return null;
        loadDocumentIntoSession(unsent.doc);
        void saver.flush(mapId);
        return unsent.doc;
      };
      const local = openUnsent();
      if (local) return local;
      // A tab that crashed may have left changes behind
      if (!preloaded && saver.mayTakeOver(mapId)) {
        setOpeningMapId(mapId);
        await saver.takeOver();
        if (token !== openTokenRef.current) return null;
        const left = openUnsent();
        if (left) return left;
        setOpeningMapId(null);
        if (saver.hasNoRoomFor(mapId)) callbacksRef.current.onLeftBehind?.();
      }

      const copy = preloaded || !known ? null : loadOfflineCache(mapId);
      if (copy && isSameVersion(copy, known) && usable(copy)) {
        saver.track(copy);
        loadDocumentIntoSession(copy);
        void refreshOpenMap();
        return copy;
      }

      if (!preloaded) setOpeningMapId(mapId);
      try {
        const serverDoc = preloaded ?? (await getMap(mapId));
        if (token !== openTokenRef.current) return null;
        // An upload that belongs to this map may have ended while it was loading
        const changedMeanwhile = openUnsent();
        if (changedMeanwhile) return changedMeanwhile;
        saver.track(serverDoc);
        loadDocumentIntoSession(serverDoc);
        return serverDoc;
      } catch (err) {
        if (token !== openTokenRef.current) return null;
        const cached = isGone(err) ? null : loadOfflineCache(mapId);
        if (cached) {
          saver.track(cached, connectionProblem(err));
          loadDocumentIntoSession(cached);
          void recoverDraftsRef.current();
          return cached;
        }
        // The previous map must not stay under the address of this one
        dropDocument();
        const gone = isGone(err);
        const text = gone ? GONE_TEXT : errorText(err, 'Mindmap konnte nicht geladen werden.');
        setLoadError({ mapId, gone, text });
        return null;
      }
    },
    [dropDocument, loadDocumentIntoSession, refreshOpenMap, saver],
  );

  onReplacedRef.current = (mapId) => {
    refreshUnsent();
    void recoverDraftsRef.current();
    if (latestDocRef.current?.id !== mapId) return;
    const unsent = saver.unsent(mapId);
    if (unsent) {
      loadDocumentIntoSession(unsent.doc);
    } else {
      dropDocument();
      void openMap(mapId);
    }
  };

  /** A new map on this device, at once on screen. It goes to the server in the background. */
  const createLocalMap = useCallback(
    (title: string): MindmapDocument => {
      openTokenRef.current += 1;
      if (latestDocRef.current) void saver.flush(latestDocRef.current.id);
      setLoadError(null);
      setConflictDialogOpen(false);
      const created = createMindmap({ id: newMapId(), title });
      saver.create(created);
      loadDocumentIntoSession(created);
      return created;
    },
    [loadDocumentIntoSession, saver],
  );

  const closeMap = useCallback(() => {
    openTokenRef.current += 1;
    if (latestDocRef.current) void saver.flush(latestDocRef.current.id);
    dropDocument();
  }, [dropDocument, saver]);

  const commitChange = useCallback(
    (
      updater: (current: MindmapDocument) => MindmapDocument,
      actionName?: string,
    ): MindmapDocument | null => {
      const current = latestDocRef.current;
      if (!current) return null;
      const next = updater(current);
      if (next === current) return current;
      historyRef.current?.push(next, actionName);
      latestDocRef.current = next;
      setDoc(next);
      syncUndoFlags();
      saver.change(next);
      callbacksRef.current.onDocumentChange?.();
      return next;
    },
    [saver, syncUndoFlags],
  );

  const stepHistory = useCallback(
    (direction: 'undo' | 'redo'): HistoryStep | null => {
      const history = historyRef.current;
      if (!history) return null;
      const before = history.present;
      const target = direction === 'undo' ? history.undo() : history.redo();
      if (!target) return null;
      const after: MindmapDocument = { ...target, revision: expectedRevisionRef.current };
      history.replacePresent(after);
      latestDocRef.current = after;
      setDoc(after);
      syncUndoFlags();
      saver.change(after);
      callbacksRef.current.onDocumentChange?.();
      return { before, after };
    },
    [saver, syncUndoFlags],
  );
  /** Opens the collapsed branches around a node. Not an undo step. Returns false if there is no such node. */
  const expandToNode = useCallback(
    (nodeId: string): boolean => {
      const current = latestDocRef.current;
      if (!current?.nodes[nodeId]) return false;
      const next = expandAncestors(current, nodeId);
      if (next !== current) {
        historyRef.current?.replacePresent(next);
        latestDocRef.current = next;
        setDoc(next);
        saver.change(next);
      }
      return true;
    },
    [saver],
  );

  const undo = useCallback(() => stepHistory('undo'), [stepHistory]);
  const redo = useCallback(() => stepHistory('redo'), [stepHistory]);

  // Measured size feedback from ResizeObserver: updates layout WITHOUT pushing history or dirtying save
  const applyMeasuredSizes = useCallback((updates: Array<{ id: string; size: Size }>) => {
    const current = latestDocRef.current;
    if (!current || updates.length === 0) return;

    const changed = updates.filter(({ id, size }) => {
      const known = current.nodes[id]?.size;
      return known && (Math.abs(known.width - size.width) >= 2 || Math.abs(known.height - size.height) >= 2);
    });
    if (changed.length === 0) return;
    const next = setNodeSizes(current, changed, current.updatedAt);
    latestDocRef.current = next;
    historyRef.current?.replacePresent(next);
    setDoc(next);
    saver.refine(next);
  }, [saver]);

  /** Remembers a node created without text, see OpenEdit.created. */
  const trackNewNode = useCallback(
    (base: MindmapDocument | null, nodeId: string | null, text: string) => {
      if (base && nodeId && !text) openEditRef.current = openEdit(base, nodeId, true);
    },
    [],
  );

  const addChildNode = useCallback(
    (parentId: string, text = ''): string | null => {
      const base = latestDocRef.current;
      let createdId: string | null = null;
      commitChange((current) => {
        const color =
          parentId === current.rootId ? pickNextBranchColor(current) : null;
        const res = addChild(current, parentId, text, { color });
        createdId = res.nodeId;
        return res.doc;
      });
      trackNewNode(base, createdId, text);
      return createdId;
    },
    [commitChange, trackNewNode],
  );

  const addSiblingNode = useCallback(
    (nodeId: string, position: 'after' | 'before' = 'after', text = ''): string | null => {
      const base = latestDocRef.current;
      let createdId: string | null = null;
      commitChange((current) => {
        const target = current.nodes[nodeId];
        const isRootLevel = !target || target.parentId === null || target.parentId === current.rootId;
        const color = isRootLevel ? pickNextBranchColor(current) : null;
        const res = addSibling(current, nodeId, text, { position, color });
        createdId = res.nodeId;
        return res.doc;
      });
      trackNewNode(base, createdId, text);
      return createdId;
    },
    [commitChange, trackNewNode],
  );

  /** Adds pasted text as nodes, in one undo step. */
  const addPastedNodes = useCallback(
    (parentId: string, lines: TextLine[]) => {
      commitChange((current) => insertPastedLines(current, parentId, lines, pickNextBranchColor));
    },
    [commitChange],
  );

  const writeNodeText = useCallback(
    (nodeId: string, text: string, options: { final: boolean; keepEmpty?: boolean }): boolean => {
      const history = historyRef.current;
      if (!history) return false;
      const before = history.present;
      if (openEditRef.current?.nodeId !== nodeId) {
        openEditRef.current = openEdit(before, nodeId, false);
      }
      const kept = applyNodeText(history, openEditRef.current, text, options);
      if (options.final) openEditRef.current = null;
      if (history.present !== before) {
        latestDocRef.current = history.present;
        setDoc(history.present);
        saver.change(history.present);
        callbacksRef.current.onDocumentChange?.();
      }
      syncUndoFlags();
      return kept;
    },
    [saver, syncUndoFlags],
  );

  /** Saves the text while the editor stays open. */
  const saveNodeDraft = useCallback(
    (nodeId: string, text: string) => {
      writeNodeText(nodeId, text, { final: false });
    },
    [writeNodeText],
  );

  /** Ends editing. Returns false if the node was new, stayed empty and was removed again. */
  const commitNodeText = useCallback(
    (nodeId: string, text: string, keepEmpty = false) =>
      writeNodeText(nodeId, text, { final: true, keepEmpty }),
    [writeNodeText],
  );

  /** A change with every letter, or nearly. Until the field is left or a pause is too long, it is one undo step. */
  const typeInto = useCallback(
    (field: string, maxPause: number, updater: (current: MindmapDocument) => MindmapDocument) => {
      const history = historyRef.current;
      const before = history?.present;
      commitChange(updater);
      if (!history || !before || history.present === before) return;
      const change = { field, before, at: Date.now(), maxPause };
      typingRef.current = continueTyping(history, typingRef.current, change);
    },
    [commitChange],
  );

  /** The field for the title or the note was left. */
  const finishTyping = useCallback(() => {
    if (historyRef.current && typingRef.current) endTyping(historyRef.current, typingRef.current);
    typingRef.current = null;
    syncUndoFlags();
  }, [syncUndoFlags]);

  const renameMapTitle = useCallback(
    (title: string) => typeInto('title', Infinity, (current) => renameMap(current, title)),
    [typeInto],
  );

  const deleteNodeById = useCallback(
    (nodeId: string): { nextSelectId: string | null; removedChildrenCount: number } => {
      let nextSelectId: string | null = null;
      let removedChildrenCount = 0;
      openEditRef.current = null;

      commitChange((current) => {
        if (nodeId === current.rootId) return current;
        const target = current.nodes[nodeId];
        if (!target) return current;

        const beforeCount = Object.keys(current.nodes).length;
        const next = deleteNode(current, nodeId);
        const afterCount = Object.keys(next.nodes).length;
        removedChildrenCount = Math.max(0, beforeCount - afterCount - 1);

        nextSelectId = nodeAfterDelete(current, nodeId);
        return next;
      });

      return { nextSelectId, removedChildrenCount };
    },
    [commitChange],
  );

  const duplicateNodeById = useCallback(
    (nodeId: string): string | null => {
      let newId: string | null = null;
      commitChange((current) => {
        if (!current.nodes[nodeId] || nodeId === current.rootId) return current;
        const copy = duplicateSubtree(current, nodeId);
        newId = copy.nodeId;
        return copy.doc;
      });
      return newId;
    },
    [commitChange],
  );

  const moveNodeTo = useCallback(
    (
      nodeId: string,
      newParentId: string,
      insertIndex?: number,
      side?: 'left' | 'right',
    ) => {
      commitChange((current) => {
        try {
          return moveNode(current, nodeId, newParentId, insertIndex, { side });
        } catch {
          return current;
        }
      });
    },
    [commitChange],
  );

  const setNodePositionAt = useCallback(
    (nodeId: string, position: Point, moveSubtree = true) => {
      commitChange((current) => {
        try {
          return setNodePosition(current, nodeId, position, { moveSubtree });
        } catch {
          return current;
        }
      });
    },
    [commitChange],
  );

  const resetNodePositionById = useCallback(
    (nodeId: string, includeSubtree = false) => {
      commitChange((current) => {
        try {
          return resetNodePosition(current, nodeId, { includeSubtree });
        } catch {
          return current;
        }
      });
    },
    [commitChange],
  );

  const resetAllLayout = useCallback(() => {
    commitChange((current) => resetLayout(current));
  }, [commitChange]);

  const reorderSiblingNode = useCallback(
    (nodeId: string, direction: 'up' | 'down') => {
      commitChange((current) => {
        try {
          return reorderSibling(current, nodeId, direction);
        } catch {
          return current;
        }
      });
    },
    [commitChange],
  );

  const toggleCollapseNode = useCallback(
    (nodeId: string, collapsed?: boolean) => {
      commitChange((current) => {
        const node = current.nodes[nodeId];
        if (!node || node.childIds.length === 0) return current;
        return toggleCollapse(current, nodeId, collapsed);
      });
    },
    [commitChange],
  );

  const setNodeColorValue = useCallback(
    (nodeId: string, color: NodeColorId | null) => {
      commitChange((current) => {
        const node = current.nodes[nodeId];
        if (!node || node.color === color) return current;
        return setNodeColor(current, nodeId, color);
      });
    },
    [commitChange],
  );

  const toggleNodeTaskFlag = useCallback(
    (nodeId: string) => {
      commitChange((current) => toggleNodeTask(current, nodeId));
    },
    [commitChange],
  );

  const toggleTaskCheckedFlag = useCallback(
    (nodeId: string) => {
      commitChange((current) => toggleTaskChecked(current, nodeId));
    },
    [commitChange],
  );

  const setNodeNoteText = useCallback(
    (nodeId: string, note: string, maxPause = Infinity) =>
      typeInto(`note:${nodeId}`, maxPause, (current) => setNodeNote(current, nodeId, note)),
    [typeInto],
  );

  const addCrossLinkEdge = useCallback(
    (fromId: string, toId: string, label = ''): string | null => {
      let createdLinkId: string | null = null;
      commitChange((current) => {
        if (fromId === toId) return current;
        const exists = current.crossLinks.some(
          (l) =>
            (l.fromId === fromId && l.toId === toId) ||
            (l.fromId === toId && l.toId === fromId),
        );
        if (exists) return current;
        const res = addCrossLink(current, fromId, toId, label, null);
        createdLinkId = res.linkId;
        return res.doc;
      }, 'Verbindung anlegen');
      return createdLinkId;
    },
    [commitChange],
  );

  const updateCrossLinkEdge = useCallback(
    (linkId: string, label: string) => {
      commitChange((current) => {
        const existing = current.crossLinks.find((l) => l.id === linkId);
        if (!existing || existing.label === label) return current;
        return updateCrossLink(current, linkId, { label });
      }, 'Verbindung beschriften');
    },
    [commitChange],
  );

  const reconnectCrossLinkEdge = useCallback(
    (
      linkId: string,
      end: CrossLinkEnd,
      targetNodeId: string,
    ): CrossLinkReconnectValidation => {
      const current = latestDocRef.current;
      if (!current) {
        return { ok: false, reason: 'missing', message: 'Mindmap nicht geladen.' };
      }
      const check = validateCrossLinkReconnect(current, linkId, end, targetNodeId);
      if (!check.ok || check.unchanged) return check;
      commitChange(
        (docNow) =>
          updateCrossLink(
            docNow,
            linkId,
            end === 'from' ? { fromId: targetNodeId } : { toId: targetNodeId },
          ),
        'Verbindung umhängen',
      );
      return check;
    },
    [commitChange],
  );

  const removeCrossLinkEdge = useCallback(
    (linkId: string) => {
      commitChange((current) => removeCrossLink(current, linkId), 'Verbindung löschen');
    },
    [commitChange],
  );

  // ---------- Etappe 3: Attachments (Images & SVG Sketches) ----------
  /**
   * Changes a map that is not necessarily open, e.g. when an upload ends after switching to another one.
   * Returns false if `change` had nothing to change. Throws if the map cannot be loaded.
   */
  const changeMap = useCallback(
    async (
      mapId: string,
      change: (current: MindmapDocument) => MindmapDocument,
    ): Promise<boolean> => {
      const isOpen = () => latestDocRef.current?.id === mapId;
      if (!isOpen() && !saver.unsent(mapId)) {
        const loaded = await getMap(mapId);
        // It may have been opened or changed in the meantime
        if (!isOpen() && !saver.unsent(mapId)) {
          const next = change(loaded);
          if (next === loaded) return false;
          saver.track(loaded);
          saver.change(next);
          return true;
        }
      }
      if (isOpen()) {
        const before = latestDocRef.current;
        return commitChange(change) !== before;
      }
      const current = saver.unsent(mapId)!.doc;
      const next = change(current);
      if (next !== current) saver.change(next);
      return next !== current;
    },
    [commitChange, saver],
  );

  const isRecoveringRef = useRef(false);
  const recoverAgainRef = useRef(false);
  /** Puts text into its map that was still in an open field when this tab or a closed one crashed. */
  const recoverDrafts = async () => {
    await saver.takeOver();
    for (const left of await drafts.left()) {
      const { mapId, text } = left.draft;
      // First what was stored together with the map, or it has to wait until the field on screen is left
      const isBusy = () => latestDocRef.current?.id === mapId && Boolean(callbacksRef.current.isEditing?.());
      if (isBusy() || saver.isHoldingBack) continue;
      let fits = true;
      let isLater = false;
      try {
        await changeMap(mapId, (current) => {
          isLater = isBusy();
          if (isLater) return current;
          const next = withDraft(current, left.draft);
          fits = next !== null;
          return next ?? current;
        });
      } catch (err) {
        if (!isGone(err)) continue;
        fits = false;
      }
      if (isLater) continue;
      const isKept = fits
        ? !saver.hasUnsecured()
        : !text.trim() || (callbacksRef.current.onDraftWithoutPlace?.(text) ?? false);
      if (isKept) drafts.remove(left);
    }
  };
  recoverDraftsRef.current = async () => {
    recoverAgainRef.current = true;
    if (isRecoveringRef.current) return;
    isRecoveringRef.current = true;
    try {
      while (recoverAgainRef.current) {
        recoverAgainRef.current = false;
        await recoverDrafts();
      }
    } finally {
      isRecoveringRef.current = false;
    }
  };

  const removeNodeAttachment = useCallback(
    (nodeId: string, attachmentId: string) => {
      commitChange((current) => removeAttachment(current, nodeId, attachmentId));
    },
    [commitChange],
  );

  // ---------- Etappe 4: Paperless-ngx Links ----------
  const addNodePaperlessLink = useCallback(
    (nodeId: string, link: PaperlessLink) => {
      commitChange((current) => {
        const node = current.nodes[nodeId];
        if (!node) return current;
        if (node.paperlessLinks.some((l) => l.documentId === link.documentId)) {
          return current;
        }
        const now = new Date().toISOString();
        return computeLayout({
          ...current,
          updatedAt: now,
          nodes: {
            ...current.nodes,
            [nodeId]: {
              ...node,
              paperlessLinks: [...node.paperlessLinks, link],
              updatedAt: now,
            },
          },
        });
      });
    },
    [commitChange],
  );

  const removeNodePaperlessLink = useCallback(
    (nodeId: string, documentId: number) => {
      commitChange((current) => {
        const node = current.nodes[nodeId];
        if (!node) return current;
        const nextLinks = node.paperlessLinks.filter((l) => l.documentId !== documentId);
        if (nextLinks.length === node.paperlessLinks.length) return current;
        const now = new Date().toISOString();
        return computeLayout({
          ...current,
          updatedAt: now,
          nodes: {
            ...current.nodes,
            [nodeId]: {
              ...node,
              paperlessLinks: nextLinks,
              updatedAt: now,
            },
          },
        });
      });
    },
    [commitChange],
  );

  const bringBackBranch = useCallback(
    (version: MindmapDocument, nodeId: string) => {
      commitChange((current) => restoreBranch(current, version, nodeId));
    },
    [commitChange],
  );

  /**
   * Brings back an older version as a normal change, so that undo works. What is unsent goes out first:
   * the server then has the present state as a version too. Returns false if that was not possible.
   */
  const restoreVersion = useCallback(
    async (version: MindmapDocument): Promise<boolean> => {
      if (!(await saver.flush(version.id))) return false;
      if (latestDocRef.current?.id !== version.id) return false;
      openEditRef.current = null;
      commitChange((current) =>
        computeLayout({
          ...version,
          revision: current.revision,
          createdAt: current.createdAt,
          updatedAt: new Date().toISOString(),
        }),
      );
      return true;
    },
    [commitChange, saver],
  );

  /** Shows a document that is already on the server and drops everything unsent. */
  const replaceFromServer = useCallback(
    (serverDoc: MindmapDocument) => {
      saver.discard(serverDoc.id);
      saver.track(serverDoc);
      refreshUnsent();
      // The answer may come after another map was opened
      if (latestDocRef.current?.id === serverDoc.id) {
        loadDocumentIntoSession(serverDoc);
      }
      callbacksRef.current.onMapSaved?.(serverDoc);
    },
    [loadDocumentIntoSession, refreshUnsent, saver],
  );

  /** Sends what is left of a map. Returns false if something could not be saved. */
  const flushMap = useCallback((mapId: string) => saver.flush(mapId), [saver]);

  /** True if the newest version of the map is here: it is open or has unsent changes. */
  const isLocal = useCallback(
    (mapId: string) => latestDocRef.current?.id === mapId || saver.unsent(mapId) !== null,
    [saver],
  );

  /** For files, which need the map on the server. Waits if it is just being created there. */
  const ensureOnServer = useCallback(
    async (mapId: string): Promise<void> => {
      if (!saver.isOnServer(mapId)) await saver.flush(mapId);
      if (!saver.isOnServer(mapId)) throw new ApiNetworkError();
    },
    [saver],
  );

  /** Forgets a map that was deleted, with everything unsent. */
  const forgetMap = useCallback(
    (mapId: string) => {
      saver.discard(mapId);
      removeOfflineCache(mapId);
      refreshUnsent();
    },
    [refreshUnsent, saver],
  );

  /** For a map that was deleted elsewhere: keeps the local version as a new map. */
  const saveOpenMapAsNew = useCallback(async (): Promise<MindmapDocument | null> => {
    const local = latestDocRef.current;
    if (!local) return null;
    const created = await createMap({ title: local.title, map: local });
    forgetMap(local.id);
    callbacksRef.current.onMapCreated?.(created);
    return created;
  }, [forgetMap]);

  // ---------- Conflict Resolution ----------
  const openConflict = useCallback(
    () => (latestDocRef.current ? saver.state(latestDocRef.current.id).conflict : null),
    [saver],
  );

  /** Loads the other version again while the dialog is open. Returns true if it has changed since. */
  const refreshConflict = useCallback(async (): Promise<boolean> => {
    const shown = openConflict();
    return shown ? saver.refreshConflict(shown.mapId) : false;
  }, [openConflict, saver]);

  /** The conflict to act on. Throws if the user has not seen the newest version of the other side. */
  const confirmedConflict = useCallback(async (): Promise<ConflictState | null> => {
    const shown = openConflict();
    if (!shown) return null;
    if ((await refreshConflict()) && openConflict()) throw new UserError(OTHER_CHANGED_MESSAGE);
    return openConflict();
  }, [openConflict, refreshConflict]);

  /** Copies keep their id over several attempts, so that a lost answer does not lead to a second copy. */
  const copyIdsRef = useRef(new Map<string, string>());
  const copyVersion = useCallback(
    async (version: MindmapDocument, note: string): Promise<MindmapDocument> => {
      const key = `${note} ${contentHash(version)}`;
      const id = copyIdsRef.current.get(key) ?? newMapId();
      copyIdsRef.current.set(key, id);
      try {
        const title = `${version.title} (${note}, ${formatDayMonth(new Date())})`;
        return await createMap({ id, title, map: version });
      } catch (err) {
        if (err instanceof ApiError && err.code === 'already_exists') return getMap(id);
        throw err;
      }
    },
    [],
  );

  /** Returns false if this version is chosen but could not be sent yet. */
  const keepLocalVersion = useCallback(
    async (mapId: string): Promise<boolean> => {
      const saved = await saver.keepLocal(mapId);
      if (openConflict()) throw new UserError(OTHER_CHANGED_MESSAGE);
      return saved;
    },
    [openConflict, saver],
  );

  /** This version stays open, the other one becomes a new map. */
  const resolveConflictKeepBoth = useCallback(async (): Promise<MindmapDocument | null> => {
    const active = await confirmedConflict();
    if (!active) return null;
    const copy = await copyVersion(active.serverDoc, 'andere Fassung');
    callbacksRef.current.onMapCreated?.(copy);
    await keepLocalVersion(active.mapId);
    return copy;
  }, [confirmedConflict, copyVersion, keepLocalVersion]);

  /** Returns null if there was nothing to decide any more, otherwise as keepLocalVersion. */
  const resolveConflictKeepLocal = useCallback(async (): Promise<boolean | null> => {
    const active = await confirmedConflict();
    return active && keepLocalVersion(active.mapId);
  }, [confirmedConflict, keepLocalVersion]);

  /** Returns false if there was nothing to decide any more. */
  const resolveConflictKeepServer = useCallback(async (): Promise<boolean> => {
    const active = await confirmedConflict();
    if (!active) return false;

    // Without this copy in the trash the local version would be gone, so a failure stops here
    const backup = await copyVersion(active.localDoc, 'verworfen');
    await deleteMap(backup.id);
    replaceFromServer(active.serverDoc);
    return true;
  }, [confirmedConflict, copyVersion, replaceFromServer]);

  return {
    doc,
    openingMapId,
    loadError,
    saveStatus,
    lastSavedAt,
    conflict,
    conflictDialogOpen,
    setConflictDialogOpen,
    canUndo,
    canRedo,
    undoActionName,
    redoActionName,
    openMap,
    createLocalMap,
    closeMap,
    undo,
    redo,
    expandToNode,
    applyMeasuredSizes,
    addChildNode,
    addSiblingNode,
    addPastedNodes,
    saveNodeDraft,
    keepDraft,
    finishDraft,
    commitNodeText,
    renameMapTitle,
    finishTyping,
    deleteNodeById,
    duplicateNodeById,
    moveNodeTo,
    setNodePositionAt,
    resetNodePositionById,
    resetAllLayout,
    reorderSiblingNode,
    toggleCollapseNode,
    setNodeColorValue,
    toggleNodeTaskFlag,
    toggleTaskCheckedFlag,
    setNodeNoteText,
    addCrossLinkEdge,
    updateCrossLinkEdge,
    reconnectCrossLinkEdge,
    removeCrossLinkEdge,
    changeMap,
    removeNodeAttachment,
    addNodePaperlessLink,
    removeNodePaperlessLink,
    restoreVersion,
    bringBackBranch,
    refreshConflict,
    resolveConflictKeepBoth,
    resolveConflictKeepLocal,
    resolveConflictKeepServer,
    flushMap,
    forgetMap,
    isLocal,
    ensureOnServer,
    refreshOpenMap,
    needingDecision,
    waitingMaps,
    saveOpenMapAsNew,
  };
}
