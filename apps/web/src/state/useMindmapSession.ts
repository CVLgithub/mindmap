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
  ApiConflictError,
  ApiNetworkError,
  createMap,
  deleteMap,
  getMap,
  saveMap,
} from '../api/client';
import {
  clearPending,
  loadOfflineCache,
  loadPending,
  saveMapMetaFromDoc,
  saveOfflineCache,
  savePending,
} from './storage';
import { applyNodeText, type OpenEdit } from './nodeText';
import { formatDayMonth, pickNextBranchColor } from '../utils/format';

export type SaveStatus = 'saved' | 'saving' | 'offline' | 'conflict';

export interface ConflictState {
  mapId: string;
  localDoc: MindmapDocument;
  serverDoc: MindmapDocument;
  expectedRevision: number;
  serverRevision: number;
}

export interface SessionCallbacks {
  onMapSaved?: (doc: MindmapDocument) => void;
  onMapCreated?: (doc: MindmapDocument) => void;
  onConflictDetected?: () => void;
  onOnlineRecovered?: () => void;
}

const DEBOUNCE_MS = 450;
const SAVING_INDICATOR_DELAY_MS = 400;
const OFFLINE_RETRY_MS = 2000;

export function useMindmapSession(callbacks: SessionCallbacks) {
  const [doc, setDoc] = useState<MindmapDocument | null>(null);
  const [loading, setLoading] = useState<boolean>(false);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [saveStatus, setSaveStatus] = useState<SaveStatus>('saved');
  const [lastSavedAt, setLastSavedAt] = useState<string | null>(null);
  const [conflict, setConflict] = useState<ConflictState | null>(null);
  const [conflictDialogOpen, setConflictDialogOpen] = useState<boolean>(false);
  const [canUndo, setCanUndo] = useState<boolean>(false);
  const [canRedo, setCanRedo] = useState<boolean>(false);

  const historyRef = useRef<HistoryStack<MindmapDocument> | null>(null);
  const latestDocRef = useRef<MindmapDocument | null>(null);
  const openEditRef = useRef<OpenEdit | null>(null);
  const expectedRevisionRef = useRef<number>(1);
  const dirtyVersionRef = useRef<number>(0);
  const syncedVersionRef = useRef<number>(0);
  const inFlightRef = useRef<boolean>(false);
  const needsResaveRef = useRef<boolean>(false);
  const debounceTimerRef = useRef<number | null>(null);
  const retryTimerRef = useRef<number | null>(null);
  const savingIndicatorTimerRef = useRef<number | null>(null);
  const wasOfflineRef = useRef<boolean>(false);
  const conflictRef = useRef<ConflictState | null>(null);
  const callbacksRef = useRef<SessionCallbacks>(callbacks);

  callbacksRef.current = callbacks;
  conflictRef.current = conflict;

  const clearTimers = useCallback(() => {
    if (debounceTimerRef.current !== null) {
      window.clearTimeout(debounceTimerRef.current);
      debounceTimerRef.current = null;
    }
    if (retryTimerRef.current !== null) {
      window.clearTimeout(retryTimerRef.current);
      retryTimerRef.current = null;
    }
    if (savingIndicatorTimerRef.current !== null) {
      window.clearTimeout(savingIndicatorTimerRef.current);
      savingIndicatorTimerRef.current = null;
    }
  }, []);

  const syncUndoFlags = useCallback(() => {
    const h = historyRef.current;
    setCanUndo(Boolean(h && h.canUndo));
    setCanRedo(Boolean(h && h.canRedo));
  }, []);

  const executeSave = useCallback(async () => {
    const current = latestDocRef.current;
    if (!current) return;
    if (conflictRef.current && conflictRef.current.mapId === current.id) {
      return;
    }
    if (inFlightRef.current) {
      needsResaveRef.current = true;
      return;
    }
    if (dirtyVersionRef.current === syncedVersionRef.current) {
      return;
    }

    inFlightRef.current = true;
    needsResaveRef.current = false;
    const versionBeingSaved = dirtyVersionRef.current;
    const mapId = current.id;
    const expectedRev = expectedRevisionRef.current;

    // Delay showing "Speichert…" by 400ms so fast saves don't flicker (DESIGN.md §8.1)
    if (savingIndicatorTimerRef.current !== null) {
      window.clearTimeout(savingIndicatorTimerRef.current);
    }
    savingIndicatorTimerRef.current = window.setTimeout(() => {
      if (inFlightRef.current && !conflictRef.current) {
        setSaveStatus('saving');
      }
    }, SAVING_INDICATOR_DELAY_MS);

    try {
      const saved = await saveMap(mapId, current, expectedRev);

      if (savingIndicatorTimerRef.current !== null) {
        window.clearTimeout(savingIndicatorTimerRef.current);
        savingIndicatorTimerRef.current = null;
      }

      // If user navigated to a different map while request was in flight, still clear pending for saved map
      if (latestDocRef.current?.id !== mapId) {
        clearPending(mapId);
        saveOfflineCache(saved);
        inFlightRef.current = false;
        return;
      }

      expectedRevisionRef.current = saved.revision;
      setLastSavedAt(saved.updatedAt);

      const latestNow = latestDocRef.current;
      if (latestNow) {
        const updatedPresent: MindmapDocument = {
          ...latestNow,
          revision: saved.revision,
          updatedAt:
            dirtyVersionRef.current === versionBeingSaved
              ? saved.updatedAt
              : latestNow.updatedAt,
        };
        latestDocRef.current = updatedPresent;
        historyRef.current?.replacePresent(updatedPresent);
        setDoc(updatedPresent);
      }

      saveOfflineCache(saved);
      saveMapMetaFromDoc(saved);

      if (dirtyVersionRef.current === versionBeingSaved) {
        syncedVersionRef.current = versionBeingSaved;
        clearPending(mapId);
        setSaveStatus('saved');
        if (wasOfflineRef.current) {
          wasOfflineRef.current = false;
          callbacksRef.current.onOnlineRecovered?.();
        }
      } else {
        // Newer local edits arrived while PUT was in flight -> update pending & save again
        if (latestDocRef.current) {
          savePending(mapId, latestDocRef.current, saved.revision);
        }
        needsResaveRef.current = true;
      }

      callbacksRef.current.onMapSaved?.(saved);
    } catch (err) {
      if (savingIndicatorTimerRef.current !== null) {
        window.clearTimeout(savingIndicatorTimerRef.current);
        savingIndicatorTimerRef.current = null;
      }

      if (latestDocRef.current?.id !== mapId) {
        inFlightRef.current = false;
        return;
      }

      if (err instanceof ApiConflictError) {
        const latestLocal = latestDocRef.current ?? current;
        savePending(mapId, latestLocal, expectedRev);
        const nextConflict: ConflictState = {
          mapId,
          localDoc: latestLocal,
          serverDoc: err.serverMap,
          expectedRevision: err.expectedRevision,
          serverRevision: err.serverRevision,
        };
        conflictRef.current = nextConflict;
        setConflict(nextConflict);
        setConflictDialogOpen(true);
        setSaveStatus('conflict');
        callbacksRef.current.onConflictDetected?.();
      } else if (err instanceof ApiNetworkError) {
        wasOfflineRef.current = true;
        setSaveStatus('offline');
        if (latestDocRef.current) {
          savePending(mapId, latestDocRef.current, expectedRev);
        }
        if (retryTimerRef.current !== null) {
          window.clearTimeout(retryTimerRef.current);
        }
        retryTimerRef.current = window.setTimeout(() => {
          retryTimerRef.current = null;
          void executeSave();
        }, OFFLINE_RETRY_MS);
      } else {
        // Unexpected error: keep pending safely & treat as offline retryable
        wasOfflineRef.current = true;
        setSaveStatus('offline');
        if (retryTimerRef.current !== null) {
          window.clearTimeout(retryTimerRef.current);
        }
        retryTimerRef.current = window.setTimeout(() => {
          retryTimerRef.current = null;
          void executeSave();
        }, OFFLINE_RETRY_MS * 2);
      }
    } finally {
      inFlightRef.current = false;
      if (
        needsResaveRef.current &&
        !conflictRef.current &&
        latestDocRef.current?.id === mapId
      ) {
        needsResaveRef.current = false;
        void executeSave();
      }
    }
  }, []);

  const scheduleSave = useCallback(
    (nextDoc: MindmapDocument, immediate = false) => {
      dirtyVersionRef.current += 1;
      // CRITICAL: Persist unsaved changes synchronously to localStorage immediately
      savePending(nextDoc.id, nextDoc, expectedRevisionRef.current);

      if (conflictRef.current && conflictRef.current.mapId === nextDoc.id) {
        setConflict((prev) => (prev ? { ...prev, localDoc: nextDoc } : null));
        return;
      }

      if (debounceTimerRef.current !== null) {
        window.clearTimeout(debounceTimerRef.current);
        debounceTimerRef.current = null;
      }

      if (immediate) {
        void executeSave();
      } else {
        debounceTimerRef.current = window.setTimeout(() => {
          debounceTimerRef.current = null;
          void executeSave();
        }, DEBOUNCE_MS);
      }
    },
    [executeSave],
  );

  // Online event immediately triggers pending retry
  useEffect(() => {
    const onOnline = () => {
      if (
        latestDocRef.current &&
        dirtyVersionRef.current !== syncedVersionRef.current &&
        !conflictRef.current
      ) {
        if (retryTimerRef.current !== null) {
          window.clearTimeout(retryTimerRef.current);
          retryTimerRef.current = null;
        }
        void executeSave();
      }
    };
    window.addEventListener('online', onOnline);
    return () => {
      window.removeEventListener('online', onOnline);
    };
  }, [executeSave]);

  useEffect(() => {
    return () => {
      clearTimers();
    };
  }, [clearTimers]);

  const loadDocumentIntoSession = useCallback(
    (loaded: MindmapDocument, expectedRev: number, markDirty: boolean) => {
      clearTimers();
      const laidOut = computeLayout(loaded);
      historyRef.current = new HistoryStack<MindmapDocument>(laidOut);
      latestDocRef.current = laidOut;
      openEditRef.current = null;
      expectedRevisionRef.current = expectedRev;
      dirtyVersionRef.current = markDirty ? 1 : 0;
      syncedVersionRef.current = 0;
      inFlightRef.current = false;
      needsResaveRef.current = false;
      setDoc(laidOut);
      setLastSavedAt(laidOut.updatedAt);
      syncUndoFlags();
      saveOfflineCache(laidOut);
    },
    [clearTimers, syncUndoFlags],
  );

  const openMap = useCallback(
    async (mapId: string, preloaded?: MindmapDocument): Promise<MindmapDocument | null> => {
      clearTimers();
      setLoading(true);
      setLoadError(null);
      setConflict(null);
      conflictRef.current = null;
      setConflictDialogOpen(false);
      wasOfflineRef.current = false;

      const pending = loadPending(mapId);

      if (preloaded && !pending) {
        loadDocumentIntoSession(preloaded, preloaded.revision, false);
        setSaveStatus('saved');
        setLoading(false);
        return preloaded;
      }

      try {
        const serverDoc = preloaded ?? (await getMap(mapId));
        if (pending) {
          if (serverDoc.revision === pending.expectedRevision) {
            // Local pending edits are cleanly ahead of server -> restore & sync immediately
            loadDocumentIntoSession(pending.doc, pending.expectedRevision, true);
            setSaveStatus('offline');
            wasOfflineRef.current = true;
            setLoading(false);
            void executeSave();
            return pending.doc;
          } else {
            // Server changed concurrently while local edits were buffered -> Conflict!
            loadDocumentIntoSession(pending.doc, pending.expectedRevision, true);
            const nextConflict: ConflictState = {
              mapId,
              localDoc: pending.doc,
              serverDoc,
              expectedRevision: pending.expectedRevision,
              serverRevision: serverDoc.revision,
            };
            conflictRef.current = nextConflict;
            setConflict(nextConflict);
            setConflictDialogOpen(true);
            setSaveStatus('conflict');
            setLoading(false);
            return pending.doc;
          }
        }

        loadDocumentIntoSession(serverDoc, serverDoc.revision, false);
        setSaveStatus('saved');
        setLoading(false);
        return serverDoc;
      } catch (err) {
        if (pending) {
          // Offline after reload: load local pending doc and keep retrying!
          loadDocumentIntoSession(pending.doc, pending.expectedRevision, true);
          wasOfflineRef.current = true;
          setSaveStatus('offline');
          setLoading(false);
          retryTimerRef.current = window.setTimeout(() => {
            retryTimerRef.current = null;
            void executeSave();
          }, OFFLINE_RETRY_MS);
          return pending.doc;
        }

        const cached = loadOfflineCache(mapId);
        if (cached) {
          loadDocumentIntoSession(cached, cached.revision, false);
          wasOfflineRef.current = true;
          setSaveStatus('offline');
          setLoading(false);
          return cached;
        }

        const message =
          err instanceof Error ? err.message : 'Mindmap konnte nicht geladen werden.';
        setLoadError(message);
        setLoading(false);
        return null;
      }
    },
    [clearTimers, executeSave, loadDocumentIntoSession],
  );

  const closeMap = useCallback(() => {
    clearTimers();
    latestDocRef.current = null;
    historyRef.current = null;
    conflictRef.current = null;
    setDoc(null);
    setConflict(null);
    setConflictDialogOpen(false);
    setSaveStatus('saved');
    setCanUndo(false);
    setCanRedo(false);
  }, [clearTimers]);

  const commitChange = useCallback(
    (
      updater: (current: MindmapDocument) => MindmapDocument,
      options?: { immediate?: boolean },
    ): MindmapDocument | null => {
      const current = latestDocRef.current;
      if (!current) return null;
      const next = updater(current);
      if (next === current) return current;
      historyRef.current?.push(next);
      latestDocRef.current = next;
      setDoc(next);
      syncUndoFlags();
      scheduleSave(next, options?.immediate ?? false);
      return next;
    },
    [scheduleSave, syncUndoFlags],
  );

  const undo = useCallback((): MindmapDocument | null => {
    const h = historyRef.current;
    if (!h || !h.canUndo) return null;
    const prev = h.undo();
    if (!prev) return null;
    const synced: MindmapDocument = {
      ...prev,
      revision: expectedRevisionRef.current,
    };
    h.replacePresent(synced);
    latestDocRef.current = synced;
    setDoc(synced);
    syncUndoFlags();
    scheduleSave(synced);
    return synced;
  }, [scheduleSave, syncUndoFlags]);

  const redo = useCallback((): MindmapDocument | null => {
    const h = historyRef.current;
    if (!h || !h.canRedo) return null;
    const next = h.redo();
    if (!next) return null;
    const synced: MindmapDocument = {
      ...next,
      revision: expectedRevisionRef.current,
    };
    h.replacePresent(synced);
    latestDocRef.current = synced;
    setDoc(synced);
    syncUndoFlags();
    scheduleSave(synced);
    return synced;
  }, [scheduleSave, syncUndoFlags]);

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
        scheduleSave(history.present);
      }
      syncUndoFlags();
      return kept;
    },
    [scheduleSave, syncUndoFlags],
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

        if (target.parentId && next.nodes[target.parentId]) {
          const parent = next.nodes[target.parentId]!;
          nextSelectId = parent.childIds[0] ?? parent.id;
        } else {
          nextSelectId = next.rootId;
        }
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
  const replaceFromServer = useCallback(
    (restoredDoc: MindmapDocument) => {
      clearPending(restoredDoc.id);
      conflictRef.current = null;
      setConflict(null);
      setConflictDialogOpen(false);
      loadDocumentIntoSession(restoredDoc, restoredDoc.revision, false);
      setSaveStatus('saved');
      callbacksRef.current.onMapSaved?.(restoredDoc);
    },
    [loadDocumentIntoSession],
  );

  // ---------- Conflict Resolution ----------
  const resolveConflictKeepBoth = useCallback(async (): Promise<MindmapDocument | null> => {
    const active = conflictRef.current;
    if (!active) return null;

    const copyTitle = `${active.localDoc.title} (lokale Fassung, ${formatDayMonth(new Date())})`;
    const createdCopy = await createMap({
      title: copyTitle,
      map: active.localDoc,
    });

    clearPending(active.mapId);
    conflictRef.current = null;
    setConflict(null);
    setConflictDialogOpen(false);
    loadDocumentIntoSession(active.serverDoc, active.serverDoc.revision, false);
    setSaveStatus('saved');
    callbacksRef.current.onMapCreated?.(createdCopy);
    callbacksRef.current.onMapSaved?.(active.serverDoc);
    return createdCopy;
  }, [loadDocumentIntoSession]);

  const resolveConflictKeepLocal = useCallback(async (): Promise<boolean> => {
    const active = conflictRef.current;
    if (!active) return false;

    const saved = await saveMap(
      active.mapId,
      active.localDoc,
      active.serverRevision,
    );
    clearPending(active.mapId);
    conflictRef.current = null;
    setConflict(null);
    setConflictDialogOpen(false);
    loadDocumentIntoSession(saved, saved.revision, false);
    setSaveStatus('saved');
    callbacksRef.current.onMapSaved?.(saved);
    return true;
  }, [loadDocumentIntoSession]);

  const resolveConflictKeepServer = useCallback(async (): Promise<boolean> => {
    const active = conflictRef.current;
    if (!active) return false;

    // Best-effort backup of local edits into trash so even "Server übernehmen" is reversible
    try {
      const backupTitle = `${active.localDoc.title} (verworfen, ${formatDayMonth(new Date())})`;
      const backup = await createMap({
        title: backupTitle,
        map: active.localDoc,
      });
      await deleteMap(backup.id);
    } catch {
      /* non-fatal */
    }

    clearPending(active.mapId);
    conflictRef.current = null;
    setConflict(null);
    setConflictDialogOpen(false);
    loadDocumentIntoSession(active.serverDoc, active.serverDoc.revision, false);
    setSaveStatus('saved');
    callbacksRef.current.onMapSaved?.(active.serverDoc);
    return true;
  }, [loadDocumentIntoSession]);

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
    applyMeasuredSizes,
    addChildNode,
    addSiblingNode,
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
    triggerSyncNow: executeSave,
  };
}
