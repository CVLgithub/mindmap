import { useCallback, useEffect, useRef, useState } from 'react';
import {
  HistoryStack,
  addChild,
  addCrossLink,
  addSibling,
  computeLayout,
  deleteNode,
  moveNode,
  removeCrossLink,
  renameNode,
  setMapTitle,
  setNodeColor,
  setNodeNote,
  setNodeSize,
  toggleCollapse,
  toggleNodeTask,
  toggleTaskChecked,
  updateCrossLink,
  type MindmapDocument,
  type NodeAttachment,
  type NodeColorId,
  type PaperlessLink,
  type Size,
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
  clearPending,
  listPendingEntries,
  loadOfflineCache,
  loadPending,
  saveOfflineCache,
  savePending,
  saveSentHashes,
} from './storage';
import { MapSaver, type ConflictState, type SaveState, type SaveStatus } from './mapSaver';
import { applyNodeText, type OpenEdit } from './nodeText';
import { expandAncestors, nodeAfterDelete } from './treeSelection';
import { formatDayMonth, pickNextBranchColor } from '../utils/format';
import { insertPastedLines, type PastedLine } from '../utils/pasteText';

export type { ConflictState, SaveStatus } from './mapSaver';

export interface SessionCallbacks {
  onMapSaved?: (doc: MindmapDocument) => void;
  onMapCreated?: (doc: MindmapDocument) => void;
  onOnlineRecovered?: () => void;
  /** The user changed the open document, or another one was opened. */
  onDocumentChange?: () => void;
  /** The page is about to be hidden or closed: last chance to hand over an open draft. */
  onHide?: () => void;
}

/** A map, open or not, whose changes need a decision. */
export interface MapNeedingDecision {
  mapId: string;
  title: string;
  status: SaveStatus;
  rejectedWith: number | null;
}

/** A step of undo or redo. */
export interface HistoryStep {
  before: MindmapDocument;
  after: MindmapDocument;
}

export function useMindmapSession(callbacks: SessionCallbacks) {
  const [doc, setDoc] = useState<MindmapDocument | null>(null);
  const [loading, setLoading] = useState<boolean>(false);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [saveStatus, setSaveStatus] = useState<SaveStatus>('saved');
  const [lastSavedAt, setLastSavedAt] = useState<string | null>(null);
  const [conflict, setConflict] = useState<ConflictState | null>(null);
  const [conflictDialogOpen, setConflictDialogOpen] = useState<boolean>(false);
  const [needingDecision, setNeedingDecision] = useState<MapNeedingDecision[]>([]);
  const [canUndo, setCanUndo] = useState<boolean>(false);
  const [canRedo, setCanRedo] = useState<boolean>(false);

  const historyRef = useRef<HistoryStack<MindmapDocument> | null>(null);
  const latestDocRef = useRef<MindmapDocument | null>(null);
  const openEditRef = useRef<OpenEdit | null>(null);
  const expectedRevisionRef = useRef<number>(1);
  const openTokenRef = useRef<number>(0);
  const saveStatusRef = useRef<SaveStatus>('saved');
  const callbacksRef = useRef<SessionCallbacks>(callbacks);

  callbacksRef.current = callbacks;

  const syncUndoFlags = useCallback(() => {
    const h = historyRef.current;
    setCanUndo(Boolean(h && h.canUndo));
    setCanRedo(Boolean(h && h.canRedo));
  }, []);

  const showSaveState = useCallback((state: SaveState) => {
    saveStatusRef.current = state.status;
    setSaveStatus(state.status);
    setConflict(state.conflict);
  }, []);

  const saverRef = useRef<MapSaver | null>(null);
  const refreshNeedingDecision = useCallback(() => {
    const next = saverRef.current!.waitingForDecision().map(({ state, doc: local }) => ({
      mapId: state.mapId,
      title: local.title,
      status: state.status,
      rejectedWith: state.rejectedWith,
    }));
    setNeedingDecision((prev) => (JSON.stringify(prev) === JSON.stringify(next) ? prev : next));
  }, []);

  const handleSaveState = (state: SaveState, saved?: MindmapDocument) => {
    refreshNeedingDecision();
    if (saved) {
      saveOfflineCache(saved);
      callbacksRef.current.onMapSaved?.(saved);
    }

    // Maps that were left are still being sent, but only the open one shows its status
    const current = latestDocRef.current;
    if (current?.id !== state.mapId) return;

    if (saved) {
      expectedRevisionRef.current = saved.revision;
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

  const [saver] = useState(
    () =>
      new MapSaver({
        save: saveMap,
        store: {
          save: savePending,
          load: loadPending,
          saveSent: saveSentHashes,
          clear: clearPending,
          list: listPendingEntries,
        },
        onChange: (state, saved) => handleSaveStateRef.current(state, saved),
      }),
  );

  saverRef.current = saver;

  // Changes left behind by an earlier session go out on start, on return and with the connection.
  useEffect(() => {
    const send = () => saver.resume();
    const hide = () => {
      callbacksRef.current.onHide?.();
      saver.flushAll();
    };
    // The browser asks before leaving; nothing else can keep changes that fit nowhere
    const onBeforeUnload = (e: BeforeUnloadEvent) => {
      if (saver.hasUnsecured()) e.preventDefault();
    };
    const onVisibility = () => (document.visibilityState === 'hidden' ? hide() : send());
    send();
    window.addEventListener('online', send);
    window.addEventListener('pagehide', hide);
    window.addEventListener('beforeunload', onBeforeUnload);
    document.addEventListener('visibilitychange', onVisibility);
    return () => {
      window.removeEventListener('online', send);
      window.removeEventListener('pagehide', hide);
      window.removeEventListener('beforeunload', onBeforeUnload);
      document.removeEventListener('visibilitychange', onVisibility);
    };
  }, [saver]);

  const loadDocumentIntoSession = useCallback(
    (loaded: MindmapDocument) => {
      const laidOut = computeLayout(loaded);
      historyRef.current = new HistoryStack<MindmapDocument>(laidOut);
      latestDocRef.current = laidOut;
      openEditRef.current = null;
      expectedRevisionRef.current = loaded.revision;
      setDoc(laidOut);
      setLastSavedAt(laidOut.updatedAt);
      syncUndoFlags();
      saveOfflineCache(laidOut);
      showSaveState(saver.state(loaded.id));
      setLoading(false);
      callbacksRef.current.onDocumentChange?.();
    },
    [saver, showSaveState, syncUndoFlags],
  );

  const openMap = useCallback(
    async (mapId: string, preloaded?: MindmapDocument): Promise<MindmapDocument | null> => {
      const token = ++openTokenRef.current;
      const previousId = latestDocRef.current?.id;
      if (previousId && previousId !== mapId) void saver.flush(previousId);
      setLoading(true);
      setLoadError(null);
      setConflictDialogOpen(false);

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

      try {
        const serverDoc = preloaded ?? (await getMap(mapId));
        if (token !== openTokenRef.current) return null;
        saver.track(mapId, serverDoc.revision);
        loadDocumentIntoSession(serverDoc);
        return serverDoc;
      } catch (err) {
        if (token !== openTokenRef.current) return null;
        const gone = err instanceof ApiError && err.status === 404;
        const cached = gone ? null : loadOfflineCache(mapId);
        if (cached) {
          const offline = err instanceof ApiNetworkError && err.status === null;
          saver.track(mapId, cached.revision, offline ? 'offline' : 'retrying');
          loadDocumentIntoSession(cached);
          return cached;
        }

        const message = gone
          ? 'Diese Mindmap gibt es nicht mehr. Vielleicht liegt sie im Papierkorb.'
          : err instanceof Error ? err.message : 'Mindmap konnte nicht geladen werden.';
        setLoadError(message);
        setLoading(false);
        return null;
      }
    },
    [loadDocumentIntoSession, saver],
  );

  const closeMap = useCallback(() => {
    openTokenRef.current += 1;
    if (latestDocRef.current) void saver.flush(latestDocRef.current.id);
    latestDocRef.current = null;
    historyRef.current = null;
    setDoc(null);
    setLoading(false);
    showSaveState({ mapId: '', status: 'saved', conflict: null, rejectedWith: null });
    setConflictDialogOpen(false);
    setCanUndo(false);
    setCanRedo(false);
  }, [saver, showSaveState]);

  const commitChange = useCallback(
    (updater: (current: MindmapDocument) => MindmapDocument): MindmapDocument | null => {
      const current = latestDocRef.current;
      if (!current) return null;
      const next = updater(current);
      if (next === current) return current;
      historyRef.current?.push(next);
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

    let working = current;
    let changed = false;
    for (const item of updates) {
      const existing = working.nodes[item.id];
      if (!existing) continue;
      if (
        Math.abs(existing.size.width - item.size.width) >= 2 ||
        Math.abs(existing.size.height - item.size.height) >= 2
      ) {
        working = setNodeSize(working, item.id, item.size, working.updatedAt);
        changed = true;
      }
    }

    if (changed) {
      latestDocRef.current = working;
      historyRef.current?.replacePresent(working);
      setDoc(working);
    }
  }, []);

  /** Remembers a node created without text, see OpenEdit.created. */
  const trackNewNode = useCallback(
    (base: MindmapDocument | null, nodeId: string | null, text: string) => {
      if (base && nodeId && !text) openEditRef.current = { nodeId, base, created: true };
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
    (parentId: string, lines: PastedLine[]) => {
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
        openEditRef.current = { nodeId, base: before, created: false };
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

  const renameMapTitle = useCallback(
    (title: string) => {
      const trimmed = title.trim();
      if (!trimmed) return;
      commitChange((current) => {
        if (current.title === trimmed) return current;
        let next = setMapTitle(current, trimmed);
        const root = next.nodes[next.rootId];
        if (root && root.text === current.title) {
          next = renameNode(next, next.rootId, trimmed, { syncRootTitle: true });
        }
        return next;
      });
    },
    [commitChange],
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
        const source = current.nodes[nodeId];
        if (!source || nodeId === current.rootId) return current;
        const res = addSibling(current, nodeId, source.text, {
          position: 'after',
          color: source.color,
          task: source.task ? { checked: source.task.checked } : null,
        });
        newId = res.nodeId;
        let working = res.doc;
        if (source.note) {
          working = setNodeNote(working, newId, source.note);
        }
        return working;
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
    (nodeId: string, note: string) => {
      commitChange((current) => setNodeNote(current, nodeId, note));
    },
    [commitChange],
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
      });
      return createdLinkId;
    },
    [commitChange],
  );

  const updateCrossLinkEdge = useCallback(
    (linkId: string, label: string) => {
      commitChange((current) => updateCrossLink(current, linkId, { label }));
    },
    [commitChange],
  );

  const removeCrossLinkEdge = useCallback(
    (linkId: string) => {
      commitChange((current) => removeCrossLink(current, linkId));
    },
    [commitChange],
  );

  // ---------- Etappe 3: Attachments (Images & SVG Sketches) ----------
  const addNodeAttachment = useCallback(
    (nodeId: string, attachment: NodeAttachment) => {
      commitChange((current) => {
        const node = current.nodes[nodeId];
        if (!node) return current;
        const now = new Date().toISOString();
        const nextNode = {
          ...node,
          attachments: [...node.attachments, attachment],
          updatedAt: now,
        };
        return computeLayout({
          ...current,
          updatedAt: now,
          nodes: {
            ...current.nodes,
            [nodeId]: nextNode,
          },
        });
      });
    },
    [commitChange],
  );

  const touchNodeAttachment = useCallback(
    (nodeId: string, attachmentId: string) => {
      commitChange((current) => {
        const node = current.nodes[nodeId];
        if (!node) return current;
        const now = new Date().toISOString();
        const nextAttachments = node.attachments.map((att) =>
          att.id === attachmentId ? { ...att, createdAt: now } : att,
        );
        return {
          ...current,
          updatedAt: now,
          nodes: {
            ...current.nodes,
            [nodeId]: {
              ...node,
              attachments: nextAttachments,
              updatedAt: now,
            },
          },
        };
      });
    },
    [commitChange],
  );

  const removeNodeAttachment = useCallback(
    (nodeId: string, attachmentId: string) => {
      commitChange((current) => {
        const node = current.nodes[nodeId];
        if (!node) return current;
        const now = new Date().toISOString();
        const nextAttachments = node.attachments.filter((a) => a.id !== attachmentId);
        if (nextAttachments.length === node.attachments.length) return current;
        return computeLayout({
          ...current,
          updatedAt: now,
          nodes: {
            ...current.nodes,
            [nodeId]: {
              ...node,
              attachments: nextAttachments,
              updatedAt: now,
            },
          },
        });
      });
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

  // ---------- Etappe 5: History Restore Replace ----------
  /** Shows a document that is already on the server and drops everything unsent. */
  const replaceFromServer = useCallback(
    (serverDoc: MindmapDocument) => {
      saver.discard(serverDoc.id);
      saver.track(serverDoc.id, serverDoc.revision);
      refreshNeedingDecision();
      loadDocumentIntoSession(serverDoc);
      setConflictDialogOpen(false);
      callbacksRef.current.onMapSaved?.(serverDoc);
    },
    [loadDocumentIntoSession, refreshNeedingDecision, saver],
  );

  /** Sends what is left of a map. Returns false if something could not be saved. */
  const flushMap = useCallback((mapId: string) => saver.flush(mapId), [saver]);

  /** Forgets a map that was deleted, with everything unsent. */
  const forgetMap = useCallback(
    (mapId: string) => {
      saver.discard(mapId);
      refreshNeedingDecision();
    },
    [refreshNeedingDecision, saver],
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

  const resolveConflictKeepBoth = useCallback(async (): Promise<MindmapDocument | null> => {
    const active = openConflict();
    if (!active) return null;

    const createdCopy = await createMap({
      title: `${active.localDoc.title} (lokale Fassung, ${formatDayMonth(new Date())})`,
      map: active.localDoc,
    });
    replaceFromServer(active.serverDoc);
    callbacksRef.current.onMapCreated?.(createdCopy);
    return createdCopy;
  }, [openConflict, replaceFromServer]);

  /** Returns false if this version is chosen but could not be sent yet. */
  const resolveConflictKeepLocal = useCallback(async (): Promise<boolean> => {
    const active = openConflict();
    if (!active) return false;

    const saved = await saver.keepLocal(active.mapId);
    if (openConflict()) {
      throw new Error('Die andere Fassung wurde gerade noch geändert. Bitte noch einmal wählen.');
    }
    setConflictDialogOpen(false);
    return saved;
  }, [openConflict, saver]);

  const resolveConflictKeepServer = useCallback(async (): Promise<void> => {
    const active = openConflict();
    if (!active) return;

    // Without this copy in the trash the local version would be gone, so a failure stops here
    const backup = await createMap({
      title: `${active.localDoc.title} (verworfen, ${formatDayMonth(new Date())})`,
      map: active.localDoc,
    });
    await deleteMap(backup.id);
    replaceFromServer(active.serverDoc);
  }, [openConflict, replaceFromServer]);

  return {
    doc,
    loading,
    loadError,
    saveStatus,
    lastSavedAt,
    conflict,
    conflictDialogOpen,
    setConflictDialogOpen,
    canUndo,
    canRedo,
    openMap,
    closeMap,
    undo,
    redo,
    expandToNode,
    applyMeasuredSizes,
    addChildNode,
    addSiblingNode,
    addPastedNodes,
    saveNodeDraft,
    commitNodeText,
    renameMapTitle,
    deleteNodeById,
    duplicateNodeById,
    moveNodeTo,
    toggleCollapseNode,
    setNodeColorValue,
    toggleNodeTaskFlag,
    toggleTaskCheckedFlag,
    setNodeNoteText,
    addCrossLinkEdge,
    updateCrossLinkEdge,
    removeCrossLinkEdge,
    addNodeAttachment,
    touchNodeAttachment,
    removeNodeAttachment,
    addNodePaperlessLink,
    removeNodePaperlessLink,
    replaceFromServer,
    resolveConflictKeepBoth,
    resolveConflictKeepLocal,
    resolveConflictKeepServer,
    flushMap,
    forgetMap,
    needingDecision,
    saveOpenMapAsNew,
  };
}
