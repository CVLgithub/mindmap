import React, {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import { flushSync } from 'react-dom';
import {
  NODE_COLOR_IDS,
  findNextNodeByDirection,
  getVisibleNodeIds,
  hasManualPositions,
  parseTextLines,
  renameMap,
  type CrossLink,
  type MindmapDocument,
  type NodeAttachment,
  type NodeColorId,
} from '@mindmap/core';
import {
  ApiNetworkError,
  assetUrl,
  createMap,
  createSketchAsset,
  deleteMap,
  deleteTrashPermanently,
  getMap,
  listMaps,
  listTrash,
  restoreTrash,
  setMapPinned,
  type MapSummary,
  type TrashItem,
} from './api/client';
import {
  getLastUsedColor,
  getSidebarPreference,
  loadMapList,
  loadMapView,
  loadOpenedMaps,
  saveMapList,
  saveMapView,
  saveOpenedMaps,
  saveResume,
  setLastUsedColor,
  setSidebarPreference,
  type MapViewMode,
} from './state/storage';
import { UserError } from './utils/errorText';
import { computeEffectiveColors, formatDateTime } from './utils/format';
import { readPasted } from './utils/pasted';
import { cycleLandmark, focusActiveMapView, isMapShortcutTarget } from './utils/landmarks';
import { useTheme } from './state/useTheme';
import { useMindmapSession, type HistoryStep, type SaveStatus } from './state/useMindmapSession';
import {
  findNodes,
  indentTarget,
  nodeAfterHistoryStep,
  outdentTarget,
  outlineArrowKey,
  visibleNode,
} from './state/treeSelection';
import {
  QUICK_NOTES_ID,
  QUICK_NOTES_TITLE,
  isQuickNotesMap,
  summaryOf,
  withWaitingMaps,
  type ListProblem,
} from './state/mapList';
import { DraftTimer } from './state/draftTimer';
import { isOnDevice } from './state/pendingCopies';
import { useQuickNotes } from './state/useQuickNotes';
import { addAttachment, replaceAttachment } from './state/attachments';
import { useImageUploads } from './state/useImageUploads';
import { JUMP_MIN_ZOOM } from './utils/camera';
import { backStack } from './utils/backStack';
import { holdKeyboard, type HeldKeyboard } from './utils/keyboard';
import { ignoreSecondTap } from './utils/doubleTap';
import { useIsMobile } from './utils/screen';
import { pageOf, parseHashRoute, type AppView } from './utils/routes';
import { MAX_PASTE_LINES } from './utils/pasteText';
import { DOCK_BAR_HEIGHT, placeDock } from './utils/dock';
import type { MapActionHandlers } from './components/mapActions';
import { StartScreen, type HomeState } from './components/StartScreen';
import { TrashView } from './components/TrashView';
import { Sidebar } from './components/Sidebar';
import { Topbar } from './components/Topbar';
import {
  MindmapCanvas,
  type MindmapCanvasHandle,
} from './components/MindmapCanvas';
import { OutlineView, type OutlineViewHandle } from './components/OutlineView';
import { MobileActionBar } from './components/MobileActionBar';
import { MobileEditorBar } from './components/MobileEditorBar';
import { NoteSheet } from './components/NoteSheet';
import { FormulaToolbar } from './components/FormulaToolbar';
import { FormulaLivePreview } from './components/RichNodeText';
import { hasUnescapedDollar } from './utils/math';
import { SpaceTap } from './utils/spaceTap';
import { isDialogOpen } from './utils/dialogStack';
import {
  CrossLinkContextMenu,
  DesktopContextBar,
  NodeContextMenu,
} from './components/DesktopContextBar';
import { InspectorPanel } from './components/InspectorPanel';
import { ConflictDialog } from './components/ConflictDialog';
import { SaveProblemDialog, type SaveProblem } from './components/SaveProblemDialog';
import { SAVE_PROBLEM_NOTICE } from './state/saveStatusText';
import { downloadAsFreeplane } from './utils/downloadMap';
import { hasMod } from './utils/shortcutKeys';
import { AttachmentLightbox } from './components/AttachmentLightbox';
import { SketchEditorModal } from './components/SketchEditorModal';
import { PaperlessLinkModal } from './components/PaperlessLinkModal';
import { GlobalSearchModal } from './components/GlobalSearchModal';
import { ImportExportModal } from './components/ImportExportModal';
import { QuickNotesDialog } from './components/QuickNotesDialog';
import { HistoryModal } from './components/HistoryModal';
import {
  CanvasSearchBar,
  CrossLinkDialog,
  RenameDialog,
  ShortcutsDialog,
} from './components/Dialogs';
import { Toast, type ToastItem } from './components/Toast';

/** Longer than React needs to render the editor that takes the focus. */
const KEYBOARD_HANDOVER_MS = 300;
/** After a pause this long while typing a note, undo starts a new step. As on the Mac (DESIGN.md §8.9). */
const NOTE_PAUSE_MS = 2000;

/** After this time a quick note is written without the map. */
const QUICK_NOTE_WAIT_MS = 4000;

function within<T>(ms: number, promise: Promise<T>): Promise<T> {
  return Promise.race([
    promise,
    new Promise<never>((_, reject) => {
      window.setTimeout(() => reject(new Error('too slow')), ms);
    }),
  ]);
}

async function loadQuickNotesMap(knownId: string | undefined): Promise<MindmapDocument> {
  if (knownId) return getMap(knownId);
  try {
    return await createMap({ id: QUICK_NOTES_ID, title: QUICK_NOTES_TITLE });
  } catch {
    // It may exist although the list does not show it yet
    return getMap(QUICK_NOTES_ID);
  }
}

export function App(): React.ReactElement {
  const { theme, setTheme } = useTheme();

  const [viewportWidth, setViewportWidth] = useState<number>(() =>
    typeof window !== 'undefined' ? window.innerWidth : 1280,
  );
  const isMobile = useIsMobile();

  const [view, setView] = useState<AppView>(() => parseHashRoute().view);
  const [serverMaps, setMaps] = useState<MapSummary[]>(() => loadMapList() ?? []);
  /** The list is the one of the server, not empty because it was never loaded. */
  const [mapsKnown, setMapsKnown] = useState<boolean>(() => loadMapList() !== null);
  const [mapsLoading, setMapsLoading] = useState<boolean>(true);
  /** Why the list shown is only what this device knows. */
  const [mapsProblem, setMapsProblem] = useState<ListProblem | null>(null);
  const mapsOffline = mapsProblem !== null;
  const [trashItems, setTrashItems] = useState<TrashItem[]>([]);
  const [trashLoading, setTrashLoading] = useState<boolean>(false);
  const [trashFailed, setTrashFailed] = useState<boolean>(false);
  /** Maps opened on this device, the last one first. */
  const [openedIds, setOpenedIds] = useState<string[]>(loadOpenedMaps);
  const homeStateRef = useRef<HomeState>({ query: '', scrollTop: 0 });
  const [lastUsedColor, setLastUsedColorState] = useState<NodeColorId | null>(() =>
    getLastUsedColor(),
  );

  // Desktop UI state
  const [sidebarOpen, setSidebarOpen] = useState<boolean>(() =>
    getSidebarPreference(
      typeof window !== 'undefined' ? window.innerWidth >= 1100 : true,
    ),
  );
  const [inspectorOpen, setInspectorOpen] = useState<boolean>(false);
  const [shortcutsOpen, setShortcutsOpen] = useState<boolean>(false);

  // Etappen 3, 4, 5 modals & upload targets
  const [lightboxState, setLightboxState] = useState<{
    nodeId: string;
    attachment: NodeAttachment;
  } | null>(null);
  const [sketchState, setSketchState] = useState<{
    mapId: string;
    nodeId: string;
    existing: NodeAttachment | null;
    /** Fixed on opening: a new address would load the drawing again and drop the new strokes. */
    url: string | null;
  } | null>(null);
  const [paperlessNodeId, setPaperlessNodeId] = useState<string | null>(null);
  const [globalSearchOpen, setGlobalSearchOpen] = useState<boolean>(false);
  const [globalSearchInitialQuery, setGlobalSearchInitialQuery] = useState<string>('');
  const [importExportOpen, setImportExportOpen] = useState<boolean>(false);
  const [historyOpen, setHistoryOpen] = useState<boolean>(false);

  /** Where the image goes that is being picked. */
  const imageTargetRef = useRef<{ mapId: string; nodeId: string } | null>(null);
  const imageInputRef = useRef<HTMLInputElement | null>(null);
  const cameraInputRef = useRef<HTMLInputElement | null>(null);

  // Canvas interaction state
  const [selectedNodeId, setSelectedNodeId] = useState<string | null>(null);
  const lastSelectedIdRef = useRef<string | null>(null);
  if (selectedNodeId) lastSelectedIdRef.current = selectedNodeId;
  const [editingNodeId, setEditingNodeId] = useState<string | null>(null);
  const [editingInitialText, setEditingInitialText] = useState<string | null>(null);
  const [editingDraft, setEditingDraft] = useState<string>('');
  const [desktopFormulaBarOpen, setDesktopFormulaBarOpen] = useState<boolean>(false);
  const [connectFromId, setConnectFromId] = useState<string | null>(null);
  const [selectedLinkId, setSelectedLinkId] = useState<string | null>(null);
  const [editingLinkId, setEditingLinkId] = useState<string | null>(null);
  const [editingCrossLink, setEditingCrossLink] = useState<CrossLink | null>(null);
  const [linkContextMenu, setLinkContextMenu] = useState<{
    linkId: string;
    x: number;
    y: number;
  } | null>(null);
  const [contextMenu, setContextMenu] = useState<{
    nodeId: string;
    x: number;
    y: number;
    above?: boolean;
  } | null>(null);
  const [zoom, setZoom] = useState<number>(1);
  const [openFocusNodeId, setOpenFocusNodeId] = useState<string | null>(null);

  // In-map Search state (⌘F)
  const [searchOpen, setSearchOpen] = useState<boolean>(false);
  const [searchRequest, setSearchRequest] = useState(0);
  const openSearch = useCallback(() => {
    setSearchOpen(true);
    setSearchRequest((count) => count + 1);
  }, []);
  const [searchQuery, setSearchQuery] = useState<string>('');
  const [searchMatchIndex, setSearchMatchIndex] = useState<number>(0);
  const searchTypedAtRef = useRef<number>(0);

  // Toast state
  const [toast, setToast] = useState<ToastItem | null>(null);
  const [liveAnnouncement, setLiveAnnouncement] = useState<string>('');
  const prevSaveStatusRef = useRef<SaveStatus>('saved');
  const toastIdRef = useRef<number>(1);
  const editDraftRef = useRef<string>('');
  // Same as editingNodeId, but current within one event: "commit, then add a node" runs before React
  // renders again, and the state would still name the node that was just committed.
  const editingNodeIdRef = useRef<string | null>(null);
  const focusAfterEditRafRef = useRef<number | null>(null);
  // Set while a node created without text is edited for the first time
  const newNodeRef = useRef<{ previousId: string | null; keepEmpty: boolean } | null>(null);
  const spaceTapRef = useRef(new SpaceTap());
  const [draftTimer] = useState(() => new DraftTimer());
  /** Set while the title is being edited. */
  const titleDraftRef = useRef<{ mapId: string; title: string } | null>(null);
  const finishDraftRef = useRef<() => void>(() => {});

  const beginEdit = useCallback((nodeId: string, draft: string, keepDraft = false) => {
    if (focusAfterEditRafRef.current !== null) {
      window.cancelAnimationFrame(focusAfterEditRafRef.current);
      focusAfterEditRafRef.current = null;
    }
    editingNodeIdRef.current = nodeId;
    newNodeRef.current = null;
    editDraftRef.current = draft;
    setSelectedNodeId(nodeId);
    setEditingInitialText(keepDraft ? draft : null);
    setEditingNodeId(nodeId);
    setEditingDraft(draft);
    setDesktopFormulaBarOpen(hasUnescapedDollar(draft));
  }, []);

  /** previousId is selected again if the new node stays empty. typed is its text so far. */
  const beginNewNode = useCallback(
    (nodeId: string, previousId: string | null, typed = '') => {
      beginEdit(nodeId, typed, true);
      newNodeRef.current = { previousId, keepEmpty: false };
    },
    [beginEdit],
  );

  const canvasRef = useRef<MindmapCanvasHandle | null>(null);
  const outlineRef = useRef<OutlineViewHandle | null>(null);
  const editorStackRef = useRef<HTMLDivElement>(null);
  /** On the iPhone the canvas moves only once, when the keyboard is there. */
  const showNewNode = useCallback(
    (nodeId: string) => {
      if (!isMobile) window.setTimeout(() => canvasRef.current?.panToNode(nodeId), 40);
    },
    [isMobile],
  );

  const endEdit = useCallback(() => {
    const active = document.activeElement;
    const wasInMapEditor =
      active instanceof Element && active.closest('.mm-canvas, .mm-outline-page') !== null;
    draftTimer.cancel();
    finishDraftRef.current();
    editingNodeIdRef.current = null;
    newNodeRef.current = null;
    setEditingNodeId(null);
    setEditingInitialText(null);
    setEditingDraft('');
    setDesktopFormulaBarOpen(false);
    if (focusAfterEditRafRef.current !== null) {
      window.cancelAnimationFrame(focusAfterEditRafRef.current);
      focusAfterEditRafRef.current = null;
    }
    if (wasInMapEditor || active === document.body) {
      focusAfterEditRafRef.current = window.requestAnimationFrame(() => {
        focusAfterEditRafRef.current = null;
        if (editingNodeIdRef.current !== null || isDialogOpen()) return;
        const cur = document.activeElement;
        const inOtherField =
          cur instanceof Element &&
          cur.matches('input, textarea, select, [contenteditable="true"]');
        if (
          !inOtherField &&
          (!cur || cur === document.body || cur.closest('.mm-canvas, .mm-outline-page'))
        ) {
          focusActiveMapView();
        }
      });
    }
  }, [draftTimer]);

  const showToast = useCallback(
    (
      message: string,
      options?: { actionLabel?: string; onAction?: () => void; persistent?: boolean },
    ) => {
      toastIdRef.current += 1;
      setToast({
        id: toastIdRef.current,
        message,
        actionLabel: options?.actionLabel,
        onAction: options?.onAction,
        persistent: options?.persistent,
      });
      // Reset and re-apply so repeated identical messages are still read by VoiceOver
      setLiveAnnouncement('');
      window.requestAnimationFrame(() => setLiveAnnouncement(message));
    },
    [],
  );

  const dismissToast = useCallback(() => setToast(null), []);
  // Offers to undo the last change, valid only until the next one
  const undoToastIdRef = useRef<number | null>(null);

  const updateMapSummaryFromDoc = useCallback((saved: MindmapDocument) => {
    setMaps((prev) => {
      const pinned = prev.find((m) => m.id === saved.id)?.pinned;
      return [summaryOf(saved, pinned), ...prev.filter((m) => m.id !== saved.id)];
    });
  }, []);

  const quickNotesRef = useRef<ReturnType<typeof useQuickNotes> | null>(null);
  const session = useMindmapSession({
    onMapSaved: updateMapSummaryFromDoc,
    onMapCreated: updateMapSummaryFromDoc,
    onOnlineRecovered: () => {
      showToast('Verbindung wiederhergestellt · Gespeichert');
    },
    onDocumentChange: () => {
      const undoToastId = undoToastIdRef.current;
      undoToastIdRef.current = null;
      if (undoToastId !== null) setToast((prev) => (prev?.id === undoToastId ? null : prev));
    },
    onNewerLoaded: (loaded) => {
      const visible = new Set(getVisibleNodeIds(loaded));
      const keep = (id: string | null) => (id !== null && visible.has(id) ? id : null);
      setSelectedNodeId(keep);
      setConnectFromId(keep);
      setContextMenu(null);
      updateMapSummaryFromDoc(loaded);
      showToast('Vom anderen Gerät aktualisiert');
    },
    isEditing: () =>
      editingNodeIdRef.current !== null ||
      noteDraftRef.current !== null ||
      Boolean(document.activeElement?.matches('textarea, input[type="text"]')),
    onHide: () => {
      // The editor stays open, the text must not depend on the page coming back
      draftTimer.cancel();
      if (editingNodeIdRef.current) {
        session.saveNodeDraft(editingNodeIdRef.current, editDraftRef.current);
      }
      if (titleDraftRef.current && titleDraftRef.current.mapId === session.doc?.id) {
        session.renameMapTitle(titleDraftRef.current.title);
      }
      saveNoteRef.current();
      rememberViewRef.current();
      if (openMapId !== null) saveResume({ mapId: openMapId, at: Date.now() });
    },
    onDraftWithoutPlace: (text) => {
      const isStored = quickNotesRef.current?.keep(text) ?? false;
      if (isStored) {
        showToast('Dein letzter Text passte nicht mehr in seine Mindmap. Er liegt in „Schnellnotizen“.', { persistent: true });
      }
      return isStored;
    },
    onLeftBehind: () => {
      showToast(
        'Ein geschlossener Tab hat noch ungesicherte Änderungen an dieser Mindmap. Sie bleiben erhalten, fehlen hier aber, weil der Browserspeicher voll ist.',
        { persistent: true },
      );
    },
  });
  finishDraftRef.current = session.finishDraft;

  // ---------- Each map opens the way it was left (DESIGN.md §8.7) ----------
  const openMapId = view === 'map' ? session.doc?.id ?? null : null;
  /** Changed since the app was started, everything else is read from the device. */
  const [chosenModes, setChosenModes] = useState<Record<string, MapViewMode>>({});
  const storedMode = useMemo(
    () => (openMapId === null ? undefined : loadMapView(openMapId)?.mode),
    [openMapId],
  );
  const viewMode: MapViewMode =
    (openMapId === null ? undefined : chosenModes[openMapId]) ?? storedMode ?? 'mindmap';

  const rememberView = (mode = viewMode) => {
    if (openMapId === null) return;
    const newNode = newNodeRef.current;
    saveMapView(openMapId, {
      mode,
      selectedId: newNode ? newNode.previousId : selectedNodeId,
      camera: canvasRef.current?.getView() ?? loadMapView(openMapId)?.camera ?? null,
    });
  };
  const rememberViewRef = useRef(rememberView);
  rememberViewRef.current = rememberView;

  const changeViewMode = (mode: MapViewMode) => {
    commitActiveEditIfAny();
    if (openMapId === null) return;
    rememberView(mode);
    setOpenFocusNodeId(null);
    setChosenModes((prev) => ({ ...prev, [openMapId]: mode }));
  };

  const { waitingMaps } = session;
  const maps = useMemo(() => withWaitingMaps(serverMaps, waitingMaps), [serverMaps, waitingMaps]);
  const stuckMapIds = useMemo(
    () => new Set(waitingMaps.filter((m) => m.stuck).map((m) => m.summary.id)),
    [waitingMaps],
  );

  /** For what needs the map on the server. Explains it and returns true if the map is not there yet. */
  const isOnlyHere = useCallback(
    (mapId: string): boolean => {
      const waits = waitingMaps.some((m) => m.summary.id === mapId && m.isNew && m.stuck);
      if (waits) showToast('Geht erst mit Verbindung. Diese Mindmap ist noch nicht übertragen.');
      return waits;
    },
    [showToast, waitingMaps],
  );

  /** Returns false if the edited node was new, stayed empty and is gone again. */
  const handleCommitEdit = useCallback(
    (nodeId: string, text: string): boolean => {
      if (editingNodeIdRef.current !== nodeId) return false;
      const newNode = newNodeRef.current;
      const kept = session.commitNodeText(nodeId, text, newNode?.keepEmpty);
      endEdit();
      if (!kept && newNode) setSelectedNodeId(newNode.previousId);
      return kept;
    },
    [endEdit, session],
  );

  const commitActiveEditIfAny = useCallback((): boolean => {
    const nodeId = editingNodeIdRef.current;
    return nodeId === null || handleCommitEdit(nodeId, editDraftRef.current);
  }, [handleCommitEdit]);

  // ---------- Note of a node on the iPhone (DESIGN.md §5.2) ----------
  const [noteNodeId, setNoteNodeId] = useState<string | null>(null);
  /** Set while the sheet is open. */
  const noteDraftRef = useRef<{ nodeId: string; text: string } | null>(null);

  /** Saves what was written, as one undo step. */
  const saveNote = () => {
    const draft = noteDraftRef.current;
    const node = draft && session.doc?.nodes[draft.nodeId];
    if (draft && node && (node.note ?? '') !== draft.text) {
      session.setNodeNoteText(draft.nodeId, draft.text);
    }
  };
  const saveNoteRef = useRef(saveNote);
  saveNoteRef.current = saveNote;

  const { finishDraft, finishTyping, keepDraft, saveNodeDraft } = session;
  const closeNote = useCallback(() => {
    if (noteDraftRef.current) {
      draftTimer.cancel();
      saveNoteRef.current();
      finishTyping();
      finishDraft();
    }
    noteDraftRef.current = null;
    setNoteNodeId(null);
  }, [draftTimer, finishDraft, finishTyping]);

  const noteDoc = session.doc;
  const openNote = useCallback(
    (nodeId: string) => {
      const text = noteDoc?.nodes[nodeId]?.note ?? '';
      const keyboard = text.trim() ? null : holdKeyboard();
      noteDraftRef.current = { nodeId, text };
      setSelectedNodeId(nodeId);
      setNoteNodeId(nodeId);
      if (keyboard) window.setTimeout(keyboard.release, KEYBOARD_HANDOVER_MS);
    },
    [noteDoc],
  );

  // Track viewport resize
  useEffect(() => {
    const onResize = () => setViewportWidth(window.innerWidth);
    window.addEventListener('resize', onResize);
    return () => window.removeEventListener('resize', onResize);
  }, []);

  /** Returns false if it could not be loaded. What was loaded before stays. */
  const refreshTrash = useCallback(async (): Promise<boolean> => {
    setTrashLoading(true);
    try {
      setTrashItems(await listTrash());
      setTrashFailed(false);
      return true;
    } catch {
      setTrashFailed(true);
      return false;
    } finally {
      setTrashLoading(false);
    }
  }, []);

  const refreshLists = useCallback(async () => {
    setMapsLoading(true);
    void refreshTrash();
    try {
      setMaps(await listMaps());
      setMapsKnown(true);
      setMapsProblem(null);
    } catch (err) {
      const offline = err instanceof ApiNetworkError && err.status === null;
      setMapsProblem(offline ? 'offline' : 'error');
    } finally {
      setMapsLoading(false);
    }
  }, [refreshTrash]);

  useEffect(() => {
    if (mapsKnown) saveMapList(serverMaps);
  }, [mapsKnown, serverMaps]);

  useEffect(() => saveOpenedMaps(openedIds), [openedIds]);

  const wasOfflineRef = useRef(mapsOffline);
  wasOfflineRef.current = mapsOffline;
  useEffect(() => {
    const onOnline = () => {
      if (wasOfflineRef.current) void refreshLists();
    };
    window.addEventListener('online', onOnline);
    return () => window.removeEventListener('online', onOnline);
  }, [refreshLists]);

  /** Jumps to a node, for search results and links: opens collapsed branches, selects it, brings it into view. */
  const { expandToNode } = session;
  const revealNode = useCallback(
    (nodeId: string) => {
      if (!expandToNode(nodeId)) return;
      setSelectedNodeId(nodeId);
      // After the opened branch is rendered and measured
      window.setTimeout(() => {
        canvasRef.current?.panToNode(nodeId, { minZoom: JUMP_MIN_ZOOM });
      }, 60);
    },
    [expandToNode],
  );

  /** Counts changes of page, so that a slow answer does not take the user away from a newer one. */
  const navigationRef = useRef(0);

  /** Before another page or map is shown: finishes what is being written, closes what is about the map. */
  const leavePage = useCallback((): number => {
    rememberViewRef.current();
    commitActiveEditIfAny();
    closeNote();
    // The title is saved when its field loses the focus
    const field = document.activeElement;
    if (field instanceof HTMLElement && field.matches('.mm-topbar-title-input')) field.blur();
    setConnectFromId(null);
    setSelectedLinkId(null);
    setEditingLinkId(null);
    setSearchOpen(false);
    setSearchQuery('');
    setContextMenu(null);
    setLinkContextMenu(null);
    setEditingCrossLink(null);
    setLightboxState(null);
    setPaperlessNodeId(null);
    setHistoryOpen(false);
    return ++navigationRef.current;
  }, [closeNote, commitActiveEditIfAny]);

  const enterMap = useCallback((mapId: string) => {
    setView('map');
    backStack.open(pageOf('map', mapId));
    setOpenedIds((prev) => [mapId, ...prev.filter((id) => id !== mapId)]);
    saveResume({ mapId, at: Date.now() });
  }, []);

  // Open a map by id
  const handleOpenMap = useCallback(
    async (
      mapId: string,
      options?: {
        preloaded?: MindmapDocument;
        selectNodeId?: string;
      },
    ) => {
      leavePage();
      enterMap(mapId);

      const wasOpen = session.doc?.id === mapId;
      setOpenFocusNodeId(options?.selectNodeId ?? null);

      const loaded = await session.openMap(mapId, {
        preloaded: options?.preloaded,
        known: maps.find((m) => m.id === mapId),
        nodeId: options?.selectNodeId,
      });
      if (loaded) {
        if (options?.selectNodeId !== undefined) {
          endEdit();
          if (wasOpen) {
            revealNode(options.selectNodeId);
          } else {
            // A newly opened map is placed on this node by the canvas itself
            session.expandToNode(options.selectNodeId);
            setSelectedNodeId(options.selectNodeId);
          }
        } else {
          const remembered = loadMapView(mapId);
          const selectedId = remembered?.selectedId ?? null;
          if (remembered) {
            const isThere = selectedId !== null && getVisibleNodeIds(loaded).includes(selectedId);
            setSelectedNodeId(isThere ? selectedId : null);
          } else {
            // Nothing selected on the iPhone, so that the bar shows "+ Ast / Einpassen / Suchen"
            setSelectedNodeId(isMobile ? null : loaded.rootId);
          }
          endEdit();
        }
      }
    },
    [endEdit, enterMap, isMobile, leavePage, maps, revealNode, session],
  );

  // Initial load + URL hash restore
  useEffect(() => {
    void refreshLists();
    const initial = parseHashRoute();
    if (initial.view === 'map' && initial.mapId) {
      void handleOpenMap(initial.mapId);
    } else if (initial.view === 'trash') {
      setView('trash');
      void refreshTrash();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const showHome = useCallback(() => {
    leavePage();
    saveResume(null);
    session.closeMap();
    setView('home');
    void refreshLists();
  }, [leavePage, refreshLists, session]);

  /** Goes back in the history if the start page is the one before, and ends in showHome. */
  const handleGoHome = useCallback(() => backStack.back(pageOf('home')), []);

  const handleOpenTrash = useCallback(() => {
    leavePage();
    saveResume(null);
    session.closeMap();
    setView('trash');
    backStack.open(pageOf('trash'));
    void refreshTrash().then((loaded) => {
      if (!loaded && trashItems.length > 0) showToast('Papierkorb konnte nicht neu geladen werden.');
    });
  }, [leavePage, refreshTrash, session, showToast, trashItems]);

  // Back and forward
  backStack.onPage = () => {
    const route = parseHashRoute();
    if (route.view === 'map' && route.mapId) {
      if ((session.openingMapId ?? session.doc?.id) !== route.mapId || view !== 'map') {
        void handleOpenMap(route.mapId);
      }
    } else if (route.view === 'trash') {
      handleOpenTrash();
    } else {
      showHome();
    }
  };

  /** One tap to a new map with its first text being edited, also without connection. */
  const handleCreateMap = useCallback(() => {
    ignoreSecondTap();
    const keyboard = holdKeyboard();
    leavePage();
    const created = session.createLocalMap('Neue Mindmap');
    updateMapSummaryFromDoc(created);
    enterMap(created.id);
    setOpenFocusNodeId(null);
    beginEdit(created.rootId, created.title);
    window.setTimeout(keyboard.release, KEYBOARD_HANDOVER_MS);
  }, [beginEdit, enterMap, leavePage, session, updateMapSummaryFromDoc]);

  const quickNotes = useQuickNotes({
    maps,
    isLocal: session.isLocal,
    changeMap: session.changeMap,
    flushMap: session.flushMap,
    onDelivered: (count, saved) => {
      if (saved) updateMapSummaryFromDoc(saved);
      if (saved && session.doc?.id === saved.id) void session.refreshOpenMap();
      // One that stays until it is closed has something more important to say
      if (!toast?.persistent) showToast(count === 1 ? 'Notiz übertragen' : `${count} Notizen übertragen`);
    },
  });

  quickNotesRef.current = quickNotes;

  const [quickNoteOpening, setQuickNoteOpening] = useState(false);
  const quickNoteKeyboardRef = useRef<HeldKeyboard | null>(null);
  /**
   * One tap to a new main branch of „Schnellnotizen“ with its text being edited. The map is loaded
   * first, because a note added to an old version would cause a conflict. If that is not possible
   * right now, the note is written into a dialog and follows later.
   */
  const handleQuickNote = useCallback(async () => {
    if (quickNoteKeyboardRef.current) {
      quickNoteKeyboardRef.current.hold();
      return;
    }
    const keyboard = holdKeyboard();
    const navigation = leavePage();
    const existing = maps.find(isQuickNotesMap);
    const local = existing && session.isLocal(existing.id);
    if (!local && (mapsOffline || !navigator.onLine)) {
      quickNotes.openDialog();
      window.setTimeout(keyboard.release, KEYBOARD_HANDOVER_MS);
      return;
    }

    quickNoteKeyboardRef.current = keyboard;
    const slow = window.setTimeout(() => setQuickNoteOpening(true), 200);
    try {
      const loaded = local
        ? undefined
        : await within(
            QUICK_NOTE_WAIT_MS,
            // Waiting notes first, they would make the loaded version an old one
            quickNotes.send().then(() => loadQuickNotesMap(existing?.id)),
          );
      if (navigation !== navigationRef.current) return;
      const target = await session.openMap(loaded?.id ?? existing!.id, { preloaded: loaded });
      if (navigation !== navigationRef.current) return;
      if (!target) throw new Error('not loaded');
      if (loaded) updateMapSummaryFromDoc(loaded);
      // At once, so that no letter falls between this field and the editor
      flushSync(() => {
        enterMap(target.id);
        const nodeId = session.addChildNode(target.rootId, '');
        if (!nodeId) return;
        beginNewNode(nodeId, isMobile ? null : target.rootId, keyboard.typed());
        showNewNode(nodeId);
      });
    } catch {
      if (navigation === navigationRef.current) flushSync(() => quickNotes.openDialog(keyboard.typed()));
    } finally {
      quickNoteKeyboardRef.current = null;
      window.clearTimeout(slow);
      setQuickNoteOpening(false);
      window.setTimeout(keyboard.release, KEYBOARD_HANDOVER_MS);
    }
  }, [
    beginNewNode,
    enterMap,
    isMobile,
    leavePage,
    maps,
    mapsOffline,
    quickNotes,
    session,
    showNewNode,
    updateMapSummaryFromDoc,
  ]);

  const handleDeleteMapFromList = useCallback(
    async (map: MapSummary) => {
      commitActiveEditIfAny();
      if (isOnlyHere(map.id)) return;
      if (!(await session.flushMap(map.id))) {
        showToast('Noch nicht übertragene Änderungen. Bitte öffne die Mindmap zuerst.');
        return;
      }
      try {
        const trashed = await deleteMap(map.id);
        session.forgetMap(map.id);
        setMaps((prev) => prev.filter((m) => m.id !== map.id));
        setTrashItems((prev) => [trashed, ...prev]);

        if (session.doc?.id === map.id) {
          handleGoHome();
        }

        showToast('In den Papierkorb gelegt', {
          actionLabel: 'Rückgängig',
          onAction: async () => {
            try {
              await restoreTrash(trashed.id);
              void refreshLists();
              showToast('Mindmap wiederhergestellt');
            } catch {
              showToast('Wiederherstellen fehlgeschlagen.');
            }
          },
        });
      } catch {
        showToast('Mindmap konnte nicht gelöscht werden.');
      }
    },
    [
      commitActiveEditIfAny,
      handleGoHome,
      isOnlyHere,
      refreshLists,
      session,
      showToast,
    ],
  );

  const handleDuplicateMap = useCallback(
    async (map: MapSummary) => {
      if (isOnlyHere(map.id)) return;
      try {
        if (!(await session.flushMap(map.id))) {
          showToast('Diese Mindmap hat noch nicht übertragene Änderungen.');
          return;
        }
        const source = await getMap(map.id);
        const copy = await createMap({
          title: `${source.title} (Kopie)`,
          map: source,
        });
        updateMapSummaryFromDoc(copy);
        showToast('Mindmap dupliziert', {
          actionLabel: 'Öffnen',
          onAction: () => {
            void handleOpenMap(copy.id, { preloaded: copy });
          },
        });
      } catch {
        showToast('Duplizieren fehlgeschlagen.');
      }
    },
    [handleOpenMap, isOnlyHere, session, showToast, updateMapSummaryFromDoc],
  );

  const showPinned = (mapId: string, pinned: boolean) =>
    setMaps((prev) => prev.map((m) => (m.id === mapId ? { ...m, pinned } : m)));
  const handleTogglePin = async (map: MapSummary) => {
    if (isOnlyHere(map.id)) return;
    const pinned = !map.pinned;
    showPinned(map.id, pinned);
    try {
      await setMapPinned(map.id, pinned);
      // A list that was already on its way may have brought the old state meanwhile
      showPinned(map.id, pinned);
      showToast(pinned ? 'Angepinnt' : 'Nicht mehr angepinnt');
    } catch {
      showPinned(map.id, !pinned);
      showToast('Anpinnen geht nur mit Verbindung.');
    }
  };

  /** The map that gets a new title from the list. */
  const [renamedMap, setRenamedMap] = useState<MapSummary | null>(null);
  const openRename = (map: MapSummary) => {
    const keyboard = holdKeyboard();
    setRenamedMap(map);
    window.setTimeout(keyboard.release, KEYBOARD_HANDOVER_MS);
  };
  const handleRenameMap = async (map: MapSummary, title: string) => {
    setRenamedMap(null);
    if (title === map.title) return;
    try {
      await session.changeMap(map.id, (current) => renameMap(current, title));
    } catch {
      showToast('Umbenennen geht nur mit Verbindung.');
    }
  };

  const mapHandlers: MapActionHandlers = {
    onTogglePin: (map) => void handleTogglePin(map),
    onRename: openRename,
    onDuplicate: (map) => void handleDuplicateMap(map),
    onDelete: (map) => void handleDeleteMapFromList(map),
  };

  const handleRestoreTrashItem = useCallback(
    async (item: TrashItem) => {
      try {
        const res = await restoreTrash(item.id);
        setTrashItems((prev) => prev.filter((t) => t.id !== item.id));
        void refreshLists();
        showToast('Mindmap wiederhergestellt', {
          actionLabel: 'Öffnen',
          onAction: () => {
            void handleOpenMap(res.map.id, { preloaded: res.map });
          },
        });
      } catch {
        showToast('Wiederherstellen fehlgeschlagen.');
      }
    },
    [handleOpenMap, refreshLists, showToast],
  );

  const handleDeleteTrashItemPermanent = useCallback(
    async (item: TrashItem) => {
      try {
        await deleteTrashPermanently(item.id);
        setTrashItems((prev) => prev.filter((t) => t.id !== item.id));
        showToast('Endgültig gelöscht');
      } catch {
        showToast('Endgültiges Löschen fehlgeschlagen.');
      }
    },
    [showToast],
  );

  const handleEmptyTrash = useCallback(async () => {
    const current = [...trashItems];
    try {
      for (const item of current) {
        await deleteTrashPermanently(item.id);
      }
      setTrashItems([]);
      showToast('Papierkorb geleert');
    } catch {
      await refreshTrash();
      showToast('Papierkorb konnte nicht vollständig geleert werden.');
    }
  }, [refreshTrash, showToast, trashItems]);

  // ---------- Changes that cannot reach the server (DESIGN.md §8.1) ----------
  const [saveProblemOpen, setSaveProblemOpen] = useState<boolean>(false);
  // Notices the user already reacted to, as "map:status". A new problem brings a new notice.
  const [seenNotices, setSeenNotices] = useState<string[]>([]);
  const needingDecision = session.needingDecision;
  const conflictMapIds = useMemo(
    () => new Set(needingDecision.filter((m) => m.status === 'conflict').map((m) => m.mapId)),
    [needingDecision],
  );

  useEffect(() => {
    const keys = needingDecision.map((m) => `${m.mapId}:${m.status}`);
    setSeenNotices((prev) => (prev.every((k) => keys.includes(k)) ? prev : prev.filter((k) => keys.includes(k))));
  }, [needingDecision]);

  const openMapProblem = needingDecision.find((m) => m.mapId === openMapId) ?? null;
  const saveProblem: SaveProblem | null =
    openMapProblem && openMapProblem.status !== 'conflict'
      ? (openMapProblem.status as SaveProblem)
      : null;

  useEffect(() => {
    if (!saveProblem) setSaveProblemOpen(false);
  }, [saveProblem]);

  const showSaveProblem = useCallback(
    async (mapId: string, status: SaveStatus) => {
      setSeenNotices((prev) => [...prev, `${mapId}:${status}`]);
      dismissToast();
      if (session.doc?.id === mapId) commitActiveEditIfAny();
      else await handleOpenMap(mapId);
      if (status === 'conflict') session.setConflictDialogOpen(true);
      else setSaveProblemOpen(true);
    },
    [commitActiveEditIfAny, dismissToast, handleOpenMap, session],
  );

  const saveNotice = useMemo((): ToastItem | null => {
    const waiting = needingDecision.filter(
      (m) => !seenNotices.includes(`${m.mapId}:${m.status}`),
    );
    const next = waiting.find((m) => m.mapId === openMapId) ?? waiting[0];
    if (!next) return null;
    const text = SAVE_PROBLEM_NOTICE[next.status as keyof typeof SAVE_PROBLEM_NOTICE];
    return {
      id: 0,
      message: next.mapId === openMapId ? text : `„${next.title}“: ${text}`,
      actionLabel: 'Ansehen',
      onAction: () => void showSaveProblem(next.mapId, next.status),
      persistent: true,
    };
  }, [needingDecision, openMapId, seenNotices, showSaveProblem]);

  // ---------- Node Actions ----------
  const activeDoc = session.doc;
  const selectedNode =
    activeDoc && selectedNodeId ? activeDoc.nodes[selectedNodeId] ?? null : null;
  const selectedLink = useMemo(
    () => (activeDoc && selectedLinkId ? activeDoc.crossLinks.find((l) => l.id === selectedLinkId) ?? null : null),
    [activeDoc, selectedLinkId],
  );
  useEffect(() => {
    if (selectedLinkId && activeDoc && !activeDoc.crossLinks.some((l) => l.id === selectedLinkId)) {
      setSelectedLinkId(null);
      setEditingLinkId(null);
    }
  }, [activeDoc, selectedLinkId]);
  const selectedEffectiveColor = useMemo(() => {
    if (!activeDoc || !selectedNodeId) return null;
    return computeEffectiveColors(activeDoc).get(selectedNodeId) ?? null;
  }, [activeDoc, selectedNodeId]);
  const isRootSelected = Boolean(
    activeDoc && selectedNode && selectedNode.id === activeDoc.rootId,
  );
  const docHasManualPositions = useMemo(
    () => (activeDoc ? hasManualPositions(activeDoc) : false),
    [activeDoc],
  );

  const handleStartEditing = useCallback(
    (nodeId: string, replaceWithChar?: string) => {
      if (editingNodeIdRef.current === nodeId) return;
      commitActiveEditIfAny();
      beginEdit(
        nodeId,
        replaceWithChar ?? session.doc?.nodes[nodeId]?.text ?? '',
        replaceWithChar !== undefined,
      );
    },
    [beginEdit, commitActiveEditIfAny, session.doc],
  );

  const handleEditDraftChange = useCallback(
    (text: string) => {
      editDraftRef.current = text;
      setEditingDraft(text);
      const nodeId = editingNodeIdRef.current;
      if (nodeId !== null) {
        draftTimer.later(`node:${nodeId}`, () => {
          // In the map it shows up as not secured
          if (!keepDraft('text', nodeId, text)) saveNodeDraft(nodeId, text);
        });
      }
      if (!isMobile && hasUnescapedDollar(text)) {
        setDesktopFormulaBarOpen(true);
      }
    },
    [draftTimer, isMobile, keepDraft, saveNodeDraft],
  );

  /** Before adding another node. Returns false if a new node is open and still empty: it stays open. */
  const commitBeforeAdding = useCallback((): boolean => {
    if (newNodeRef.current && !editDraftRef.current.trim()) return false;
    return commitActiveEditIfAny();
  }, [commitActiveEditIfAny]);

  /** Selects what an undo or redo changed and brings it into view. */
  const showHistoryStep = useCallback(
    (step: HistoryStep | null) => {
      if (!step) return;
      const nodeId = nodeAfterHistoryStep(step.before, step.after, selectedNodeId);
      if (nodeId) expandToNode(nodeId);
      setSelectedNodeId(nodeId);
      if (nodeId) window.setTimeout(() => canvasRef.current?.panToNode(nodeId), 40);
    },
    [expandToNode, selectedNodeId],
  );

  const handleUndo = useCallback(() => {
    // An empty new node disappears with the commit, that already was the undo
    if (commitActiveEditIfAny()) showHistoryStep(session.undo());
  }, [commitActiveEditIfAny, session, showHistoryStep]);

  const handleRedo = useCallback(() => {
    if (commitActiveEditIfAny()) showHistoryStep(session.redo());
  }, [commitActiveEditIfAny, session, showHistoryStep]);

  const handleAddChild = useCallback(
    (parentId?: string) => {
      const targetParent = parentId ?? selectedNodeId ?? activeDoc?.rootId;
      if (!targetParent || !activeDoc?.nodes[targetParent] || !commitBeforeAdding()) return;
      const newId = session.addChildNode(targetParent, '');
      if (newId) {
        beginNewNode(newId, selectedNodeId);
        showNewNode(newId);
      }
    },
    [activeDoc, beginNewNode, commitBeforeAdding, selectedNodeId, session, showNewNode],
  );

  const handleAddSibling = useCallback(
    (position: 'after' | 'before' = 'after', nodeId?: string) => {
      const baseId = nodeId ?? selectedNodeId ?? activeDoc?.rootId;
      if (!baseId || !activeDoc?.nodes[baseId] || !commitBeforeAdding()) return;
      const newId = session.addSiblingNode(baseId, position, '');
      if (newId) {
        beginNewNode(newId, selectedNodeId);
        showNewNode(newId);
      }
    },
    [activeDoc, beginNewNode, commitBeforeAdding, selectedNodeId, session, showNewNode],
  );

  /** Reports a deletion that was just made and offers to undo exactly that. */
  const showUndoToast = useCallback(
    (message: string) => {
      showToast(message, {
        actionLabel: 'Rückgängig',
        onAction: () => {
          // Another change in the meantime has closed this offer
          if (undoToastIdRef.current !== null) showHistoryStep(session.undo());
        },
      });
      undoToastIdRef.current = toastIdRef.current;
    },
    [session, showHistoryStep, showToast],
  );

  const handleRestoreVersion = async (version: MindmapDocument): Promise<boolean> => {
    if (!(await session.restoreVersion(version))) return false;
    if (selectedNodeId && !version.nodes[selectedNodeId]) setSelectedNodeId(null);
    showUndoToast(`Stand von ${formatDateTime(version.updatedAt)} wiederhergestellt`);
    return true;
  };

  const handleDeleteNode = useCallback(
    (nodeId?: string) => {
      if (!activeDoc) return;
      const targetId = nodeId ?? selectedNodeId;
      if (!targetId || targetId === activeDoc.rootId) return;
      endEdit();
      const { nextSelectId, removedChildrenCount } = session.deleteNodeById(targetId);
      setSelectedNodeId(nextSelectId);
      if (removedChildrenCount > 0) {
        showUndoToast(`Knoten und ${removedChildrenCount} Unterknoten gelöscht`);
      }
    },
    [activeDoc, endEdit, selectedNodeId, session, showUndoToast],
  );

  const handleResetLayout = useCallback(() => {
    if (!activeDoc || !hasManualPositions(activeDoc)) return;
    commitActiveEditIfAny();
    session.resetAllLayout();
    showUndoToast('Automatisch angeordnet');
  }, [activeDoc, commitActiveEditIfAny, session, showUndoToast]);

  const handleDuplicateNode = useCallback(
    (nodeId?: string) => {
      if (!activeDoc) return;
      const targetId = nodeId ?? selectedNodeId;
      if (!targetId || targetId === activeDoc.rootId) return;
      const newId = session.duplicateNodeById(targetId);
      if (newId) {
        setSelectedNodeId(newId);
        window.setTimeout(() => canvasRef.current?.panToNode(newId), 40);
      }
    },
    [activeDoc, selectedNodeId, session],
  );

  const handleSetColor = useCallback(
    (nodeId: string, color: NodeColorId | null) => {
      session.setNodeColorValue(nodeId, color);
      if (color) {
        setLastUsedColor(color);
        setLastUsedColorState(color);
      }
    },
    [session],
  );

  const handleStartConnect = useCallback(
    (fromId: string) => {
      dismissToast();
      setConnectFromId(fromId);
      const msg = isMobile ? 'Tippe auf das Ziel' : 'Zielknoten anklicken · Esc zum Abbrechen';
      setLiveAnnouncement('');
      window.requestAnimationFrame(() => setLiveAnnouncement(msg));
    },
    [dismissToast, isMobile],
  );

  const connectNotice = useMemo((): ToastItem | null => {
    if (!connectFromId) return null;
    return {
      id: -1,
      message: isMobile ? 'Tippe auf das Ziel' : 'Zielknoten anklicken · Esc zum Abbrechen',
      actionLabel: 'Abbrechen',
      onAction: () => setConnectFromId(null),
      persistent: true,
    };
  }, [connectFromId, isMobile]);

  // Deleting, undo or a newer version from the server may take the node away
  const connectFromIsGone = connectFromId !== null && !activeDoc?.nodes[connectFromId];
  useEffect(() => {
    if (connectFromIsGone) setConnectFromId(null);
  }, [connectFromIsGone]);

  const handleCompleteConnect = useCallback(
    (targetNodeId: string) => {
      if (!connectFromId) return;
      const linkId = session.addCrossLinkEdge(connectFromId, targetNodeId, '');
      setConnectFromId(null);
      if (linkId) {
        showToast('Querverbindung erstellt');
      } else {
        showToast('Querverbindung existiert bereits');
      }
    },
    [connectFromId, session, showToast],
  );

  // Search matches inside active map
  const searchMatches = useMemo(
    () => (activeDoc ? findNodes(activeDoc, searchQuery) : []),
    [activeDoc, searchQuery],
  );

  const searchMatchSet = useMemo(() => new Set(searchMatches), [searchMatches]);
  const activeSearchMatchId =
    searchMatches.length > 0
      ? searchMatches[searchMatchIndex % searchMatches.length] ?? null
      : null;

  const searchRevealedRef = useRef(false);
  const searchJumpTimerRef = useRef<number | null>(null);

  useEffect(() => {
    setSearchMatchIndex(0);
    searchRevealedRef.current = false;
  }, [searchQuery, searchOpen]);

  useEffect(() => {
    if (!activeSearchMatchId || !searchOpen) return;
    // Wait for a pause in typing, otherwise every letter would open other branches
    const pause = Math.max(0, searchTypedAtRef.current + 250 - performance.now());
    const timer = window.setTimeout(() => {
      searchJumpTimerRef.current = null;
      searchRevealedRef.current = true;
      revealNode(activeSearchMatchId);
    }, pause);
    searchJumpTimerRef.current = timer;
    return () => {
      window.clearTimeout(timer);
      searchJumpTimerRef.current = null;
    };
  }, [activeSearchMatchId, revealNode, searchOpen]);

  // ---------- Etappe 3: Image Upload, Clipboard Paste & Sketch Handlers ----------
  const mapLabel = (mapId: string) =>
    mapId === session.doc?.id
      ? null
      : `„${maps.find((m) => m.id === mapId)?.title ?? 'Andere Mindmap'}“`;

  const { start: uploadImage, uploadsOf } = useImageUploads({
    ensureOnServer: session.ensureOnServer,
    changeMap: session.changeMap,
    onAdded: (mapId) => {
      const label = mapLabel(mapId);
      showToast(label ? `Bild zu ${label} hinzugefügt` : 'Bild hinzugefügt');
    },
    onRejected: (mapId, message) => {
      const label = mapLabel(mapId);
      showToast(label ? `${label}: ${message}` : message);
    },
    onFailed: ({ mapId, retry }) => {
      const label = mapLabel(mapId);
      showToast(label ? `Bild für ${label} nicht hochgeladen` : 'Bild nicht hochgeladen', {
        actionLabel: 'Erneut versuchen',
        onAction: retry,
      });
    },
  });
  const uploads = uploadsOf(session.doc?.id ?? null);

  const openSketch = useCallback(
    (nodeId: string, existing: NodeAttachment | null = null) => {
      const mapId = session.doc?.id;
      if (!mapId || isOnlyHere(mapId)) return;
      const url = existing && assetUrl(mapId, existing.filename, Date.now());
      setSketchState({ mapId, nodeId, existing, url });
    },
    [isOnlyHere, session.doc?.id],
  );

  const handleSaveSketch = async (svg: string, width: number, height: number) => {
    if (!sketchState) return;
    const { mapId, nodeId, existing } = sketchState;
    await session.ensureOnServer(mapId);
    // Always a new file, so that undo, older versions and copies of the node keep the previous drawing
    const { attachment } = await createSketchAsset(mapId, svg, width, height);
    const added = await session.changeMap(mapId, (doc) =>
      existing
        ? replaceAttachment(doc, nodeId, existing, attachment)
        : addAttachment(doc, nodeId, attachment),
    );
    if (!added) throw new UserError('Den Knoten zu dieser Skizze gibt es nicht mehr.');
    setSketchState(null);
    showToast('Skizze gespeichert');
  };

  const triggerImagePicker = useCallback(
    (nodeId: string, useCamera: boolean) => {
      if (!activeDoc || isOnlyHere(activeDoc.id)) return;
      imageTargetRef.current = { mapId: activeDoc.id, nodeId };
      (useCamera ? cameraInputRef : imageInputRef).current?.click();
    },
    [activeDoc, isOnlyHere],
  );

  /** The file stays on the server: undo and older versions need it. */
  const handleDeleteAttachment = useCallback(
    (nodeId: string, attachment: NodeAttachment) => {
      session.removeNodeAttachment(nodeId, attachment.id);
      setLightboxState(null);
      showUndoToast(attachment.type === 'sketch' ? 'Skizze gelöscht' : 'Bild gelöscht');
    },
    [session, showUndoToast],
  );

  const handlePasteText = useCallback(
    (nodeId: string, text: string) => {
      const lines = parseTextLines(text);
      if (lines.length === 0) return;
      if (lines.length > MAX_PASTE_LINES) {
        showToast(`Zu viele Zeilen, höchstens ${MAX_PASTE_LINES}. Nutze „Import & Export“.`);
        return;
      }
      session.addPastedNodes(nodeId, lines);
      showToast(lines.length === 1 ? 'Knoten eingefügt' : `${lines.length} Knoten eingefügt`);
    },
    [session, showToast],
  );

  // Pasting on a selected node: an image becomes an attachment, each line of text a child. While the text of a
  // node is edited, text goes there as usual, but images still go to the node
  const pasteNodeId = editingNodeId ?? selectedNodeId;
  useEffect(() => {
    if (view !== 'map' || !activeDoc || !pasteNodeId) return;
    const onPaste = (e: ClipboardEvent) => {
      if (isDialogOpen() || contextMenu || session.openingMapId || !e.clipboardData) return;
      const field =
        e.target instanceof Element && e.target.closest('input, textarea, [contenteditable="true"]');
      const isEditingNode = field && field.matches('.mm-node-textarea, .mm-outline-textarea');
      if (isEditingNode ? editingNodeId === null : field || editingNodeId !== null) return;
      const { images, text } = readPasted(e.clipboardData);
      if (images.length > 0) {
        e.preventDefault();
        // An image is enough to keep a new node
        if (newNodeRef.current) newNodeRef.current.keepEmpty = true;
        for (const image of images) uploadImage(activeDoc.id, pasteNodeId, image);
      } else if (text && !isEditingNode) {
        e.preventDefault();
        handlePasteText(pasteNodeId, text);
      }
    };
    // On Linux the middle button pastes whatever text is marked somewhere. Here it only moves the canvas
    const onMouseUp = (e: MouseEvent) => {
      if (e.button !== 1 || !(e.target instanceof Element)) return;
      if (!e.target.closest('input, textarea, [contenteditable="true"]')) e.preventDefault();
    };
    window.addEventListener('paste', onPaste);
    window.addEventListener('mouseup', onMouseUp);
    return () => {
      window.removeEventListener('paste', onPaste);
      window.removeEventListener('mouseup', onMouseUp);
    };
  }, [
    activeDoc,
    contextMenu,
    editingNodeId,
    handlePasteText,
    pasteNodeId,
    session.openingMapId,
    uploadImage,
    view,
  ]);

  // Announce only meaningful save-status changes to screen readers (never routine "Gespeichert", S7-03)
  useEffect(() => {
    const prev = prevSaveStatusRef.current;
    const next = session.saveStatus;
    prevSaveStatusRef.current = next;
    if (prev === next) return;
    let announcement = '';
    if (next === 'offline') {
      announcement = 'Offline gespeichert';
    } else if (next === 'conflict') {
      announcement = 'Konflikt';
    } else if (
      next === 'saved' &&
      (prev === 'offline' || prev === 'disconnected' || prev === 'retrying')
    ) {
      announcement = 'Wieder verbunden';
    }
    if (announcement) {
      setLiveAnnouncement('');
      window.requestAnimationFrame(() => setLiveAnnouncement(announcement));
    }
  }, [session.saveStatus]);

  // Global shortcuts available in all views: Cmd/Ctrl+K, Cmd/Ctrl+Alt+N, '?'
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (isDialogOpen()) return;
      const mod = hasMod(e);
      if (mod && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        setGlobalSearchInitialQuery('');
        setGlobalSearchOpen(true);
        return;
      }
      // Also while the map is still loading, otherwise the letters that follow would go into the map
      if (view === 'map' && mod && e.key.toLowerCase() === 'f') {
        e.preventDefault();
        openSearch();
        return;
      }
      if (mod && e.altKey && e.key.toLowerCase() === 'n') {
        if (session.openingMapId) return;
        e.preventDefault();
        if (e.shiftKey) {
          void handleQuickNote();
        } else {
          handleCreateMap();
        }
        return;
      }
      const target = e.target as HTMLElement | null;
      const inInput =
        target &&
        (target.tagName === 'INPUT' ||
          target.tagName === 'TEXTAREA' ||
          target.isContentEditable);
      if (inInput || editingNodeId !== null || editingLinkId !== null) return;
      // Nothing here has ⌃ on the Mac, without this ⌃↵ would do the same as ↵
      if (e.ctrlKey && !mod) return;
      if (!mod && !e.altKey && (e.key === '?' || (e.shiftKey && e.key === '/'))) {
        e.preventDefault();
        setShortcutsOpen(true);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [editingNodeId, handleCreateMap, handleQuickNote, openSearch, session.openingMapId, view]);

  // Focus the map/outline after loading a map or switching view mode (S7-02)
  useEffect(() => {
    if (view !== 'map' || !activeDoc || session.openingMapId || isDialogOpen()) return;
    if (editingNodeIdRef.current !== null) return;
    const id = window.requestAnimationFrame(() => {
      // Somebody may have gone to a field or a menu meanwhile, what they type is meant for that
      const isTaken = document.activeElement?.closest('input, textarea, select, [role="menu"]');
      if (!isTaken && !isDialogOpen() && editingNodeIdRef.current === null) focusActiveMapView();
    });
    return () => window.cancelAnimationFrame(id);
  }, [activeDoc?.id, session.openingMapId, view, viewMode]);

  // ---------- Global Keyboard Shortcuts (DESIGN.md §6.4) ----------
  useEffect(() => {
    if (view !== 'map' || !activeDoc) return;
    const inOutline = viewMode === 'outline';

    const spaceTap = spaceTapRef.current;
    const cancelSpaceTap = () => spaceTap.cancel();

    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key !== ' ') cancelSpaceTap();
      if (isDialogOpen() || session.openingMapId) return;
      const mod = hasMod(e);
      const target = e.target as HTMLElement | null;
      const inInput =
        target &&
        (target.tagName === 'INPUT' ||
          target.tagName === 'TEXTAREA' ||
          target.isContentEditable);

      // Shortcuts that work even from search/inputs
      if (mod && e.altKey && e.key.toLowerCase() === 's') {
        e.preventDefault();
        setSidebarOpen((v) => {
          const next = !v;
          setSidebarPreference(next);
          return next;
        });
        return;
      }

      if (mod && e.altKey && e.key.toLowerCase() === 'i') {
        e.preventDefault();
        setInspectorOpen((v) => !v);
        return;
      }

      if (e.key === 'F6') {
        e.preventDefault();
        cycleLandmark(e.shiftKey);
        return;
      }

      if (inInput || editingNodeId !== null || editingLinkId !== null) return;
      // Nothing here has ⌃ on the Mac, without this ⌃↵ would do the same as ↵
      if (e.ctrlKey && !mod) return;

      const onMap = isMapShortcutTarget(e.target);

      if (e.key === 'Escape') {
        if (connectFromId) {
          e.preventDefault();
          setConnectFromId(null);
          dismissToast();
        } else if (searchOpen) {
          e.preventDefault();
          setSearchOpen(false);
          setSearchQuery('');
        } else if (onMap) {
          setSelectedNodeId(null);
          setSelectedLinkId(null);
          setEditingLinkId(null);
        }
        return;
      }

      // Typing must not change the node behind a menu
      if (contextMenu || linkContextMenu) return;

      // Undo / Redo
      if (mod && e.key.toLowerCase() === 'z') {
        e.preventDefault();
        if (e.shiftKey) handleRedo();
        else handleUndo();
        return;
      }
      if (mod && e.key.toLowerCase() === 'y') {
        e.preventDefault();
        handleRedo();
        return;
      }

      // Zoom / Fit, in the outline these keys belong to the browser
      if (!inOutline && mod && (e.key === '+' || e.key === '=')) {
        e.preventDefault();
        canvasRef.current?.zoomIn();
        return;
      }
      if (!inOutline && mod && e.key === '-') {
        e.preventDefault();
        canvasRef.current?.zoomOut();
        return;
      }
      if (!inOutline && mod && e.key === '0') {
        e.preventDefault();
        canvasRef.current?.setZoom(1);
        return;
      }
      if (!inOutline && e.shiftKey && (e.key === '!' || e.code === 'Digit1')) {
        e.preventDefault();
        canvasRef.current?.fitView(true);
        return;
      }

      if (!inOutline && mod && e.shiftKey && e.key.toLowerCase() === 'l') {
        e.preventDefault();
        handleResetLayout();
        return;
      }

      // Node shortcuts apply only when focus is on the map/outline itself (S7-02)
      if (!onMap) return;

      // Cross-link selection shortcuts (Enter/F2 = edit label inline, Backspace/Delete = delete)
      if (!inOutline && selectedLinkId && !selectedNodeId) {
        const activeLink = activeDoc.crossLinks.find((l) => l.id === selectedLinkId);
        if (activeLink) {
          if (e.key === 'Delete' || e.key === 'Backspace') {
            e.preventDefault();
            session.removeCrossLinkEdge(activeLink.id);
            setSelectedLinkId(null);
            setEditingLinkId(null);
            showUndoToast('Querverbindung entfernt');
            return;
          }
          if (e.key === 'Enter' || e.key === 'F2') {
            e.preventDefault();
            setEditingLinkId(activeLink.id);
            return;
          }
        }
      }

      // Node-dependent shortcuts
      if (!selectedNodeId || !activeDoc.nodes[selectedNodeId]) {
        // Without a selection, Tab moves focus normally instead of trapping the keyboard (S7-02).
        // Other navigation/edit keys restore the last selection without changing anything.
        const selects = ['Enter', 'F2'].includes(e.key) || /^Arrow|^.$/u.test(e.key);
        if (selects && !mod && !e.altKey) {
          e.preventDefault();
          const last = lastSelectedIdRef.current;
          const nodeId = visibleNode(activeDoc, last && activeDoc.nodes[last] ? last : activeDoc.rootId);
          setSelectedNodeId(nodeId);
          canvasRef.current?.panToNode(nodeId);
        }
        return;
      }

      // The node may have been scrolled out of view since it was selected
      const startEditing = (char?: string) => {
        handleStartEditing(selectedNodeId, char);
        canvasRef.current?.panToNode(selectedNodeId);
      };

      if (e.key === 'Tab') {
        e.preventDefault();
        if (inOutline) {
          // Same as in the editor of a row
          const target = (e.shiftKey ? outdentTarget : indentTarget)(activeDoc, selectedNodeId);
          if (target) session.moveNodeTo(selectedNodeId, target.parentId, target.index);
          if (target || e.shiftKey) return;
        }
        handleAddChild(selectedNodeId);
        return;
      }

      if (mod && e.key === 'Enter') {
        e.preventDefault();
        session.toggleTaskCheckedFlag(selectedNodeId);
        return;
      }

      if (e.key === 'Enter') {
        e.preventDefault();
        handleAddSibling(e.shiftKey ? 'before' : 'after');
        return;
      }

      if (e.key === 'F2') {
        e.preventDefault();
        startEditing();
        return;
      }

      // Editing starts on key release: holding the space bar pans the canvas (DESIGN.md §4.1)
      if (e.key === ' ') {
        e.preventDefault();
        spaceTap.press(selectedNodeId, e.repeat);
        return;
      }

      if (e.key === 'Delete' || e.key === 'Backspace') {
        e.preventDefault();
        handleDeleteNode(selectedNodeId);
        return;
      }

      if (mod && e.key === 'ArrowLeft') {
        e.preventDefault();
        session.toggleCollapseNode(selectedNodeId, true);
        return;
      }
      if (mod && e.key === 'ArrowRight') {
        e.preventDefault();
        session.toggleCollapseNode(selectedNodeId, false);
        return;
      }

      if (!inOutline && mod && !e.shiftKey && e.key.toLowerCase() === 'l') {
        e.preventDefault();
        handleStartConnect(selectedNodeId);
        return;
      }

      // Alt+ArrowUp / Alt+ArrowDown reorders siblings
      if (e.altKey && !mod && (e.key === 'ArrowUp' || e.key === 'ArrowDown')) {
        e.preventDefault();
        session.reorderSiblingNode(
          selectedNodeId,
          e.key === 'ArrowUp' ? 'up' : 'down',
        );
        return;
      }

      // Arrow navigation via @mindmap/core findNextNodeByDirection
      if (
        e.key === 'ArrowUp' ||
        e.key === 'ArrowDown' ||
        e.key === 'ArrowLeft' ||
        e.key === 'ArrowRight'
      ) {
        e.preventDefault();
        if (inOutline) {
          const result = outlineArrowKey(activeDoc, selectedNodeId, e.key);
          if (result && 'select' in result) setSelectedNodeId(result.select);
          else if (result) session.toggleCollapseNode(selectedNodeId, result.collapse);
          return;
        }
        const dir =
          e.key === 'ArrowUp'
            ? 'up'
            : e.key === 'ArrowDown'
              ? 'down'
              : e.key === 'ArrowLeft'
                ? 'left'
                : 'right';
        const nextId = findNextNodeByDirection(activeDoc, selectedNodeId, dir);
        if (nextId) {
          setSelectedNodeId(nextId);
          canvasRef.current?.panToNode(nextId);
        }
        return;
      }

      // Color shortcuts 1-8, 0 = none (allowed on root too, matching toolbar & macOS, S7-10)
      if (!mod && !e.altKey && /^[0-8]$/.test(e.key)) {
        e.preventDefault();
        const num = Number(e.key);
        if (num === 0) {
          handleSetColor(selectedNodeId, null);
        } else {
          const color = NODE_COLOR_IDS[num - 1] ?? null;
          handleSetColor(selectedNodeId, color);
        }
        return;
      }

      // Printable character starts editing and replaces text (DESIGN.md §6.4)
      if (!mod && !e.altKey && e.key.length === 1 && !e.ctrlKey) {
        e.preventDefault();
        startEditing(e.key);
      }
    };

    const onKeyUp = (e: KeyboardEvent) => {
      if (e.key !== ' ') return;
      const nodeId = spaceTap.release();
      if (nodeId) {
        e.preventDefault();
        handleStartEditing(nodeId);
        canvasRef.current?.panToNode(nodeId);
      }
    };

    window.addEventListener('keydown', onKeyDown);
    window.addEventListener('keyup', onKeyUp);
    window.addEventListener('pointerdown', cancelSpaceTap, true);
    window.addEventListener('blur', cancelSpaceTap);
    return () => {
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('keyup', onKeyUp);
      window.removeEventListener('pointerdown', cancelSpaceTap, true);
      window.removeEventListener('blur', cancelSpaceTap);
    };
  }, [
    activeDoc,
    connectFromId,
    contextMenu,
    dismissToast,
    editingLinkId,
    editingNodeId,
    handleAddChild,
    handleAddSibling,
    handleCreateMap,
    handleDeleteNode,
    handleQuickNote,
    handleRedo,
    handleResetLayout,
    handleSetColor,
    handleStartConnect,
    handleStartEditing,
    handleUndo,
    linkContextMenu,
    searchOpen,
    selectedLinkId,
    selectedNodeId,
    session,
    showUndoToast,
    view,
    viewMode,
  ]);

  // ---------- Bar docked at the bottom on desktop (DESIGN.md §6.3) ----------
  const dock = placeDock(viewportWidth, sidebarOpen, inspectorOpen);
  const dockVisible = !isMobile && view === 'map' && viewMode === 'mindmap' && activeDoc !== null;
  const formulaPreviewOpen = editingNodeId !== null && hasUnescapedDollar(editingDraft);
  const formulaPanelOpen = formulaPreviewOpen || (editingNodeId !== null && desktopFormulaBarOpen);
  const dockElementRef = useRef<HTMLDivElement | null>(null);
  const getDockHeight = useCallback(
    () => dockElementRef.current?.offsetHeight ?? DOCK_BAR_HEIGHT,
    [],
  );

  useEffect(() => {
    const el = dockElementRef.current;
    const root = document.documentElement;
    if (!dockVisible || !el) return;
    const observer = new ResizeObserver(() => {
      root.style.setProperty('--mm-dock-height', `${el.offsetHeight}px`);
      // The formula panel must not cover the node it belongs to
      const nodeId = editingNodeIdRef.current;
      if (nodeId && el.offsetHeight > DOCK_BAR_HEIGHT) canvasRef.current?.panToNode(nodeId);
    });
    observer.observe(el);
    return () => {
      observer.disconnect();
      root.style.removeProperty('--mm-dock-height');
    };
  }, [dockVisible]);

  // A new node that is still empty stays open instead of getting another one
  const canAdd =
    editingNodeId === null || newNodeRef.current === null || editingDraft.trim() !== '';

  /** For the outline on the iPhone. Undefined if the selected node cannot go there. */
  const moveSelectedTo = (getTarget: typeof indentTarget) => {
    if (viewMode !== 'outline' || !activeDoc || !selectedNode) return undefined;
    const target = getTarget(activeDoc, selectedNode.id);
    return target
      ? () => session.moveNodeTo(selectedNode.id, target.parentId, target.index)
      : undefined;
  };

  /** For the outline on the iPhone: one place up or down among the siblings. */
  const moveSelectedBy = (step: -1 | 1) =>
    moveSelectedTo((doc, nodeId) => {
      const parentId = doc.nodes[nodeId]?.parentId;
      const siblings = parentId ? doc.nodes[parentId]?.childIds ?? [] : [];
      const index = siblings.indexOf(nodeId) + step;
      return parentId && index >= 0 && index < siblings.length ? { parentId, index } : null;
    });

  // Another map is loading, the previous one stays on screen without taking input
  const openingTitle =
    view === 'map' && session.openingMapId && activeDoc
      ? maps.find((m) => m.id === session.openingMapId)?.title ?? 'Mindmap'
      : null;

  // Keep browser tab title synced with the open view / map
  useEffect(() => {
    if (view === 'map' && (openingTitle || activeDoc)) {
      document.title = `${openingTitle ?? activeDoc!.title} – Mindmap`;
    } else if (view === 'trash') {
      document.title = 'Papierkorb – Mindmap';
    } else {
      document.title = 'Mindmap';
    }
  }, [activeDoc, openingTitle, view]);

  const contextMenuNode =
    contextMenu && activeDoc ? activeDoc.nodes[contextMenu.nodeId] ?? null : null;

  return (
    <div
      className={`mm-app${dockVisible ? ' has-dock' : ''}${editingNodeId !== null ? ' is-editing' : ''}${dock.inspectorAbove ? ' is-dock-below-inspector' : ''}${openingTitle !== null ? ' is-opening-map' : ''}`}
      style={
        {
          '--mm-dock-x': `${dock.centerX}px`,
          '--mm-dock-max-width': `${dock.maxWidth}px`,
        } as React.CSSProperties
      }
    >
      {view === 'home' && (
        <StartScreen
          homeStateRef={homeStateRef}
          maps={maps}
          openedIds={openedIds}
          trashCount={trashItems.length}
          stuckMapIds={stuckMapIds}
          conflictMapIds={conflictMapIds}
          waitingNotes={quickNotes.notes.length}
          quickNoteOpening={quickNoteOpening}
          onOpenWaitingNotes={() => quickNotes.openDialog()}
          loading={mapsLoading}
          problem={mapsProblem}
          onRetry={() => void refreshLists()}
          isAvailable={(id) => !mapsOffline || isOnDevice(id)}
          theme={theme}
          onSetTheme={setTheme}
          onOpenMap={(id) => void handleOpenMap(id)}
          onCreateMap={() => handleCreateMap()}
          onQuickNote={() => void handleQuickNote()}
          mapHandlers={mapHandlers}
          onOpenTrash={handleOpenTrash}
          onOpenShortcuts={() => setShortcutsOpen(true)}
          onOpenGlobalSearch={(q) => {
            setGlobalSearchInitialQuery(q ?? '');
            setGlobalSearchOpen(true);
          }}
          onOpenImportExport={() => setImportExportOpen(true)}
        />
      )}

      {renamedMap && (
        <RenameDialog
          title={renamedMap.title}
          onSave={(title) => void handleRenameMap(renamedMap, title)}
          onClose={() => setRenamedMap(null)}
        />
      )}

      {view === 'trash' && (
        <TrashView
          items={trashItems}
          loading={trashLoading}
          failed={trashFailed}
          onRetry={() => void refreshTrash()}
          onBack={handleGoHome}
          onRestore={handleRestoreTrashItem}
          onDeletePermanent={handleDeleteTrashItemPermanent}
          onEmptyTrash={handleEmptyTrash}
        />
      )}

      {view === 'map' && (
        <main className="mm-workspace">
          {session.openingMapId && !activeDoc && (
            <div className="mm-canvas-placeholder">
              <span>Lade Mindmap…</span>
            </div>
          )}

          {session.loadError && !activeDoc && (
            <div className="mm-canvas-placeholder">
              <p className="mm-empty-title">Mindmap nicht verfügbar</p>
              <p className="mm-empty-desc">{session.loadError.text}</p>
              <div className="mm-empty-actions">
                <button type="button" className="mm-btn mm-btn--tonal" onClick={handleGoHome}>
                  Zur Übersicht
                </button>
                <button
                  type="button"
                  className="mm-btn mm-btn--primary"
                  onClick={() => {
                    const { gone, mapId } = session.loadError!;
                    if (gone) handleOpenTrash();
                    else void handleOpenMap(mapId);
                  }}
                >
                  {session.loadError.gone ? 'Papierkorb öffnen' : 'Erneut versuchen'}
                </button>
              </div>
            </div>
          )}

          {openingTitle !== null && (
            <div className="mm-opening-note mm-glass" role="status">
              Lade Mindmap…
            </div>
          )}

          {activeDoc && (
            <>
              {/* Hidden file inputs for image library & mobile camera (Etappe 3) */}
              <input
                ref={imageInputRef}
                type="file"
                accept="image/*"
                multiple
                hidden
                onChange={(e) => {
                  const files = e.target.files ? Array.from(e.target.files) : [];
                  e.target.value = '';
                  const target = imageTargetRef.current;
                  if (target) {
                    for (const file of files) {
                      uploadImage(target.mapId, target.nodeId, file);
                    }
                  }
                }}
              />
              <input
                ref={cameraInputRef}
                type="file"
                accept="image/*"
                capture="environment"
                hidden
                onChange={(e) => {
                  const file = e.target.files?.[0];
                  e.target.value = '';
                  const target = imageTargetRef.current;
                  if (file && target) uploadImage(target.mapId, target.nodeId, file);
                }}
              />

              {viewMode === 'mindmap' ? (
                <MindmapCanvas
                  ref={canvasRef}
                  doc={activeDoc}
                  selectedNodeId={selectedNodeId}
                  editingNodeId={editingNodeId}
                  editingInitialText={editingInitialText}
                  selectedLinkId={selectedLinkId}
                  editingLinkId={editingLinkId}
                  connectFromId={connectFromId}
                  openFocusNodeId={openFocusNodeId === selectedNodeId ? openFocusNodeId : null}
                  searchMatchIds={searchMatchSet}
                  activeSearchMatchId={activeSearchMatchId}
                  isMobile={isMobile}
                  sidebarOpen={!isMobile && sidebarOpen}
                  inspectorOpen={!isMobile && inspectorOpen}
                  onSelectNode={(id) => {
                    setContextMenu(null);
                    setLinkContextMenu(null);
                    setSelectedNodeId(id);
                    if (id !== null) {
                      setSelectedLinkId(null);
                      setEditingLinkId(null);
                    }
                  }}
                  onStartEditing={handleStartEditing}
                  onCommitEdit={handleCommitEdit}
                  onSaveDraft={session.saveNodeDraft}
                  onEditDraftChange={handleEditDraftChange}
                  onAddChild={handleAddChild}
                  onToggleChecked={(id) => session.toggleTaskCheckedFlag(id)}
                  onToggleCollapse={(id) => session.toggleCollapseNode(id)}
                  onMoveNode={(nodeId, newParentId, idx, side) =>
                    session.moveNodeTo(nodeId, newParentId, idx, side)
                  }
                  onSetNodePosition={(nodeId, position, moveSubtree) =>
                    session.setNodePositionAt(nodeId, position, moveSubtree)
                  }
                  onCompleteConnect={handleCompleteConnect}
                  onSelectLink={(linkId) => {
                    setContextMenu(null);
                    setLinkContextMenu(null);
                    setSelectedLinkId(linkId);
                    if (linkId !== null) {
                      setSelectedNodeId(null);
                      if (editingLinkId && editingLinkId !== linkId) setEditingLinkId(null);
                    } else {
                      setEditingLinkId(null);
                    }
                  }}
                  onStartEditingLink={(linkId) => {
                    setLinkContextMenu(null);
                    setSelectedNodeId(null);
                    setSelectedLinkId(linkId);
                    setEditingLinkId(linkId);
                  }}
                  onCommitLinkLabel={(linkId, label) => {
                    session.updateCrossLinkEdge(linkId, label);
                  }}
                  onCancelEditingLink={() => setEditingLinkId(null)}
                  onReconnectLink={(linkId, end, targetNodeId) => {
                    const res = session.reconnectCrossLinkEdge(linkId, end, targetNodeId);
                    if (!res.ok) {
                      showToast(res.message ?? 'Ungültiges Ziel für diese Querverbindung.');
                    }
                  }}
                  onDeleteLink={(linkId) => {
                    session.removeCrossLinkEdge(linkId);
                    setSelectedLinkId(null);
                    setEditingLinkId(null);
                    showUndoToast('Querverbindung entfernt');
                  }}
                  onLinkContextMenu={(linkId, x, y) => {
                    setContextMenu(null);
                    setSelectedNodeId(null);
                    setSelectedLinkId(linkId);
                    setLinkContextMenu({ linkId, x, y });
                  }}
                  uploads={uploads}
                  onOpenAttachment={(nodeId, attachment) =>
                    setLightboxState({ nodeId, attachment })
                  }
                  onOpenNote={(nodeId) => {
                    if (isMobile) {
                      openNote(nodeId);
                    } else {
                      setSelectedNodeId(nodeId);
                      setInspectorOpen(true);
                    }
                  }}
                  onNodeContextMenu={(nodeId, x, y) => {
                    setSelectedNodeId(nodeId);
                    setContextMenu({ nodeId, x, y });
                  }}
                  onMeasuredSizes={session.applyMeasuredSizes}
                  onZoomChange={setZoom}
                  getDockHeight={getDockHeight}
                  editorStackRef={editorStackRef}
                />
              ) : (
                <OutlineView
                  ref={outlineRef}
                  doc={activeDoc}
                  selectedNodeId={selectedNodeId}
                  editingNodeId={editingNodeId}
                  editingInitialText={editingInitialText}
                  connectFromId={connectFromId}
                  sidebarOpen={!isMobile && sidebarOpen}
                  inspectorOpen={!isMobile && inspectorOpen}
                  isMobile={isMobile}
                  editorStackRef={editorStackRef}
                  onSelectNode={(id) => setSelectedNodeId(id)}
                  onCompleteConnect={handleCompleteConnect}
                  onStartEditing={(id) => handleStartEditing(id)}
                  onCommitEdit={handleCommitEdit}
                  onSaveDraft={session.saveNodeDraft}
                  onEditDraftChange={handleEditDraftChange}
                  onAddChild={(pid) => handleAddChild(pid)}
                  onAddSibling={(nid) => handleAddSibling('after', nid)}
                  onToggleChecked={(id) => session.toggleTaskCheckedFlag(id)}
                  onToggleCollapse={(id) => session.toggleCollapseNode(id)}
                  onMoveNode={(nid, newParentId, idx) =>
                    session.moveNodeTo(nid, newParentId, idx)
                  }
                  onDeleteNode={(nid) => handleDeleteNode(nid)}
                  uploads={uploads}
                  onOpenAttachment={(nodeId, attachment) =>
                    setLightboxState({ nodeId, attachment })
                  }
                />
              )}

              {/* Desktop Collapsible Glass Sidebar */}
              {!isMobile && (
                <Sidebar
                  open={sidebarOpen}
                  overlay={viewportWidth < 1100}
                  maps={maps}
                  openedIds={openedIds}
                  stuckMapIds={stuckMapIds}
                  activeMapId={session.openingMapId ?? activeDoc.id}
                  trashCount={trashItems.length}
                  onSelectMap={(id) => {
                    if (window.innerWidth < 1100) setSidebarOpen(false);
                    void handleOpenMap(id);
                  }}
                  onCreateMap={() => handleCreateMap()}
                  onQuickNote={() => void handleQuickNote()}
                  mapHandlers={mapHandlers}
                  onOpenTrash={handleOpenTrash}
                  onOpenHome={handleGoHome}
                  onOpenGlobalSearch={(q) => {
                    setGlobalSearchInitialQuery(q ?? '');
                    setGlobalSearchOpen(true);
                  }}
                  onOpenImportExport={() => setImportExportOpen(true)}
                />
              )}

              {/* Floating Glass Topbar (Mobile & Desktop) */}
              <Topbar
                title={openingTitle ?? activeDoc.title}
                saveStatus={session.saveStatus}
                lastSavedAt={session.lastSavedAt}
                canUndo={session.canUndo}
                canRedo={session.canRedo}
                undoActionName={session.undoActionName}
                redoActionName={session.redoActionName}
                hasManualPositions={docHasManualPositions}
                zoom={zoom}
                sidebarOpen={!isMobile && sidebarOpen}
                inspectorOpen={!isMobile && inspectorOpen}
                viewMode={viewMode}
                theme={theme}
                trashCount={trashItems.length}
                isMobile={isMobile}
                onBackHome={handleGoHome}
                onToggleSidebar={() => {
                  setSidebarOpen((v) => {
                    const next = !v;
                    setSidebarPreference(next);
                    return next;
                  });
                }}
                onToggleInspector={() => setInspectorOpen((v) => !v)}
                onChangeViewMode={changeViewMode}
                onTypeTitle={(title) => {
                  titleDraftRef.current = { mapId: activeDoc.id, title };
                  draftTimer.later('title', () => {
                    if (!keepDraft('title', null, title)) session.renameMapTitle(title);
                  });
                }}
                onRenameTitle={(title) => {
                  titleDraftRef.current = null;
                  draftTimer.cancel();
                  session.renameMapTitle(title);
                  session.finishTyping();
                  session.finishDraft();
                }}
                onUndo={handleUndo}
                onRedo={handleRedo}
                onZoomIn={() => canvasRef.current?.zoomIn()}
                onZoomOut={() => canvasRef.current?.zoomOut()}
                onSetZoom={(z) => canvasRef.current?.setZoom(z)}
                onFitView={() => canvasRef.current?.fitView(true)}
                onResetLayout={handleResetLayout}
                onSetTheme={setTheme}
                onOpenShortcuts={() => setShortcutsOpen(true)}
                onOpenSearch={openSearch}
                onOpenGlobalSearch={() => {
                  setGlobalSearchInitialQuery('');
                  setGlobalSearchOpen(true);
                }}
                onOpenImportExport={() => setImportExportOpen(true)}
                onOpenHistory={() => {
                  commitActiveEditIfAny();
                  setHistoryOpen(true);
                }}
                onOpenTrash={handleOpenTrash}
                onOpenSaveProblem={() => void showSaveProblem(activeDoc.id, session.saveStatus)}
                onStatusTap={(msg) => showToast(msg)}
              />

              {/* In-Map Search Overlay */}
              <CanvasSearchBar
                open={searchOpen}
                request={searchRequest}
                query={searchQuery}
                matchCount={searchMatches.length}
                activeIndex={
                  searchMatches.length > 0
                    ? searchMatchIndex % searchMatches.length
                    : 0
                }
                onChange={(q) => {
                  searchTypedAtRef.current = performance.now();
                  setSearchQuery(q);
                }}
                onPrev={() => {
                  if (!searchRevealedRef.current && activeSearchMatchId) {
                    if (searchJumpTimerRef.current !== null) window.clearTimeout(searchJumpTimerRef.current);
                    searchRevealedRef.current = true;
                    revealNode(activeSearchMatchId);
                    return;
                  }
                  setSearchMatchIndex((i) =>
                    searchMatches.length > 0
                      ? (i - 1 + searchMatches.length) % searchMatches.length
                      : 0,
                  );
                }}
                onNext={() => {
                  if (!searchRevealedRef.current && activeSearchMatchId) {
                    if (searchJumpTimerRef.current !== null) window.clearTimeout(searchJumpTimerRef.current);
                    searchRevealedRef.current = true;
                    revealNode(activeSearchMatchId);
                    return;
                  }
                  setSearchMatchIndex((i) =>
                    searchMatches.length > 0 ? (i + 1) % searchMatches.length : 0,
                  );
                }}
                onClose={() => {
                  setSearchOpen(false);
                  setSearchQuery('');
                }}
              />

              {/* Desktop: bar docked at the bottom, formula snippets and preview right above it */}
              {dockVisible && (
                <div ref={dockElementRef} className="mm-dock">
                  {formulaPanelOpen && (
                    <div
                      className="mm-dock-panel mm-menu-surface"
                      onMouseDown={(e) => e.preventDefault()}
                      onPointerDown={(e) => e.preventDefault()}
                    >
                      {formulaPreviewOpen && <FormulaLivePreview draft={editingDraft} compact />}
                      {desktopFormulaBarOpen && (
                        <FormulaToolbar
                          compact
                          onInsert={(snippet) => canvasRef.current?.insertFormulaSnippet(snippet)}
                        />
                      )}
                    </div>
                  )}
                  <DesktopContextBar
                    node={selectedNode}
                    effectiveColor={selectedEffectiveColor}
                    isRoot={isRootSelected}
                    canAdd={canAdd}
                    editing={editingNodeId !== null}
                    formulaOpen={desktopFormulaBarOpen}
                    onAddChild={() => handleAddChild()}
                    onAddSibling={() => handleAddSibling('after')}
                    onToggleChecked={() => {
                      if (selectedNode) session.toggleTaskCheckedFlag(selectedNode.id);
                    }}
                    onSetColor={(c) => {
                      if (selectedNode) handleSetColor(selectedNode.id, c);
                    }}
                    onToggleCollapse={() => {
                      if (selectedNode) session.toggleCollapseNode(selectedNode.id);
                    }}
                    onStartConnect={() => {
                      if (selectedNode && commitActiveEditIfAny()) handleStartConnect(selectedNode.id);
                    }}
                    onToggleFormula={() => setDesktopFormulaBarOpen((v) => !v)}
                    onOpenContextMenu={(x, y) => {
                      if (!selectedNode) return;
                      // The menu takes the focus, which ends editing. A new node stays, it is about this one
                      if (newNodeRef.current) newNodeRef.current.keepEmpty = true;
                      setContextMenu((open) =>
                        open?.above ? null : { nodeId: selectedNode.id, x, y, above: true },
                      );
                    }}
                  />
                </div>
              )}

              {/* Desktop Right-click Context Menu */}
              {contextMenu && contextMenuNode && (
                <NodeContextMenu
                  x={contextMenu.x}
                  y={contextMenu.y}
                  above={contextMenu.above ?? false}
                  node={contextMenuNode}
                  isRoot={contextMenuNode.id === activeDoc.rootId}
                  hasManualPositions={docHasManualPositions}
                  onClose={() => setContextMenu(null)}
                  onEdit={() => handleStartEditing(contextMenuNode.id)}
                  onAddChild={() => handleAddChild(contextMenuNode.id)}
                  onAddSibling={() => {
                    setSelectedNodeId(contextMenuNode.id);
                    handleAddSibling('after', contextMenuNode.id);
                  }}
                  onToggleTask={() => session.toggleNodeTaskFlag(contextMenuNode.id)}
                  onToggleChecked={() =>
                    session.toggleTaskCheckedFlag(contextMenuNode.id)
                  }
                  onToggleCollapse={() =>
                    session.toggleCollapseNode(contextMenuNode.id)
                  }
                  onStartConnect={() => handleStartConnect(contextMenuNode.id)}
                  onResetNodePosition={() =>
                    session.resetNodePositionById(contextMenuNode.id)
                  }
                  onResetLayout={handleResetLayout}
                  onAttachImage={() => triggerImagePicker(contextMenuNode.id, false)}
                  onDrawSketch={() => openSketch(contextMenuNode.id)}
                  onLinkPaperless={() => setPaperlessNodeId(contextMenuNode.id)}
                  onOpenInspector={() => setInspectorOpen(true)}
                  onDuplicate={() => handleDuplicateNode(contextMenuNode.id)}
                  onDelete={() => handleDeleteNode(contextMenuNode.id)}
                />
              )}

              {/* Desktop Right-click Context Menu (Cross-link) */}
              {linkContextMenu && (
                <CrossLinkContextMenu
                  x={linkContextMenu.x}
                  y={linkContextMenu.y}
                  onClose={() => setLinkContextMenu(null)}
                  onEditLabel={() => {
                    const id = linkContextMenu.linkId;
                    setLinkContextMenu(null);
                    setSelectedLinkId(id);
                    setEditingLinkId(id);
                  }}
                  onDelete={() => {
                    const id = linkContextMenu.linkId;
                    setLinkContextMenu(null);
                    session.removeCrossLinkEdge(id);
                    setSelectedLinkId(null);
                    setEditingLinkId(null);
                    showUndoToast('Querverbindung entfernt');
                  }}
                />
              )}

              {/* Desktop Optional Inspector Panel */}
              {!isMobile && (
                <div
                  style={{ display: 'contents' }}
                  onPointerDownCapture={() => {
                    // Writing a note or adding an image to a new node must not make it disappear first
                    if (newNodeRef.current) newNodeRef.current.keepEmpty = true;
                  }}
                >
                  <InspectorPanel
                    open={inspectorOpen}
                    doc={activeDoc}
                    node={selectedNode}
                    selectedLink={selectedLink}
                    onClose={() => setInspectorOpen(false)}
                    onSetColor={handleSetColor}
                    onToggleTask={(id) => session.toggleNodeTaskFlag(id)}
                    onToggleChecked={(id) => session.toggleTaskCheckedFlag(id)}
                    onToggleCollapse={(id) => session.toggleCollapseNode(id)}
                    onSetNote={(id, note) => session.setNodeNoteText(id, note, NOTE_PAUSE_MS)}
                    onLeaveNote={session.finishTyping}
                    onStartConnect={handleStartConnect}
                    onJumpToNode={revealNode}
                    onEditCrossLink={(link) => setEditingCrossLink(link)}
                    onUpdateCrossLinkLabel={(linkId, label) => {
                      session.updateCrossLinkEdge(linkId, label);
                    }}
                    onDeleteCrossLink={(linkId) => {
                      session.removeCrossLinkEdge(linkId);
                      if (selectedLinkId === linkId) {
                        setSelectedLinkId(null);
                        setEditingLinkId(null);
                      }
                      showUndoToast('Querverbindung entfernt');
                    }}
                    onPickImage={(id) => triggerImagePicker(id, false)}
                    onPickCamera={(id) => triggerImagePicker(id, true)}
                    onNewSketch={(id) => openSketch(id)}
                    onOpenAttachment={(nodeId, attachment) =>
                      setLightboxState({ nodeId, attachment })
                    }
                    onEditSketch={openSketch}
                    onDeleteAttachment={handleDeleteAttachment}
                    onOpenPaperless={(id) => setPaperlessNodeId(id)}
                    onRemovePaperlessLink={(nodeId, docId) => {
                      session.removeNodePaperlessLink(nodeId, docId);
                      showUndoToast('Dokumentverknüpfung entfernt');
                    }}
                  />
                </div>
              )}

              {/* Mobile Floating Bottom Action Bar */}
              {isMobile && (
                <MobileActionBar
                  visible={editingNodeId === null && editingLinkId === null}
                  selectedNode={selectedNode}
                  selectedLink={selectedLink}
                  isRootSelected={isRootSelected}
                  canUndo={session.canUndo}
                  canRedo={session.canRedo}
                  undoActionName={session.undoActionName}
                  redoActionName={session.redoActionName}
                  lastUsedColor={lastUsedColor}
                  onUndo={handleUndo}
                  onRedo={handleRedo}
                  onEditLink={() => {
                    if (selectedLink) setEditingLinkId(selectedLink.id);
                  }}
                  onDeleteLink={() => {
                    if (!selectedLink) return;
                    session.removeCrossLinkEdge(selectedLink.id);
                    setSelectedLinkId(null);
                    setEditingLinkId(null);
                    showUndoToast('Querverbindung entfernt');
                  }}
                  onAddMainBranch={() => handleAddChild(activeDoc.rootId)}
                  onAddChild={() => handleAddChild()}
                  onAddSibling={() => handleAddSibling('after')}
                  onEditSelected={() => {
                    if (selectedNode) handleStartEditing(selectedNode.id);
                  }}
                  onToggleChecked={() => {
                    if (selectedNode) session.toggleTaskCheckedFlag(selectedNode.id);
                  }}
                  onToggleTask={() => {
                    if (selectedNode) session.toggleNodeTaskFlag(selectedNode.id);
                  }}
                  onSetColor={(c) => {
                    if (selectedNode) handleSetColor(selectedNode.id, c);
                  }}
                  onToggleCollapse={() => {
                    if (selectedNode) session.toggleCollapseNode(selectedNode.id);
                  }}
                  onStartConnect={
                    selectedNode && viewMode === 'mindmap'
                      ? () => handleStartConnect(selectedNode.id)
                      : undefined
                  }
                  onMoveUp={moveSelectedBy(-1)}
                  onMoveDown={moveSelectedBy(1)}
                  onOutdent={moveSelectedTo(outdentTarget)}
                  onIndent={moveSelectedTo(indentTarget)}
                  onOpenNote={() => {
                    if (selectedNode) openNote(selectedNode.id);
                  }}
                  onResetNodePosition={
                    selectedNode && viewMode === 'mindmap'
                      ? () => session.resetNodePositionById(selectedNode.id)
                      : undefined
                  }
                  onPickImage={() => {
                    if (selectedNode) triggerImagePicker(selectedNode.id, false);
                  }}
                  onPickCamera={() => {
                    if (selectedNode) triggerImagePicker(selectedNode.id, true);
                  }}
                  onDrawSketch={() => {
                    if (selectedNode) openSketch(selectedNode.id);
                  }}
                  onLinkPaperless={() => {
                    if (selectedNode) setPaperlessNodeId(selectedNode.id);
                  }}
                  onDuplicate={() => handleDuplicateNode()}
                  onDelete={() => handleDeleteNode()}
                  onFitView={
                    viewMode === 'mindmap' ? () => canvasRef.current?.fitView(true) : undefined
                  }
                  onOpenSearch={openSearch}
                />
              )}

              {/* Mobile Floating Editor Bar above Virtual Keyboard */}
              {isMobile && (
                <MobileEditorBar
                  visible={editingNodeId !== null}
                  stackRef={editorStackRef}
                  canAdd={canAdd}
                  hasTask={Boolean(
                    editingNodeId && activeDoc.nodes[editingNodeId]?.task !== null,
                  )}
                  editingDraft={editingDraft}
                  onInsertSnippet={(snippet) =>
                    (canvasRef.current ?? outlineRef.current)?.insertFormulaSnippet(snippet)
                  }
                  onAddChild={() => handleAddChild(editingNodeId ?? undefined)}
                  onAddSibling={() => handleAddSibling('after')}
                  onToggleTask={() => {
                    if (editingNodeId) session.toggleNodeTaskFlag(editingNodeId);
                  }}
                  onDone={() => commitActiveEditIfAny()}
                />
              )}

              {noteNodeId !== null && activeDoc.nodes[noteNodeId] && (
                <NoteSheet
                  nodeText={activeDoc.nodes[noteNodeId].text}
                  initialText={activeDoc.nodes[noteNodeId].note ?? ''}
                  onDraftChange={(text) => {
                    noteDraftRef.current = { nodeId: noteNodeId, text };
                    draftTimer.later('note', () => {
                      if (!keepDraft('note', noteNodeId, text)) saveNoteRef.current();
                    });
                  }}
                  onClose={closeNote}
                />
              )}

              {/* Etappe 3: Attachment Lightbox */}
              <AttachmentLightbox
                mapId={activeDoc.id}
                attachments={
                  lightboxState
                    ? activeDoc.nodes[lightboxState.nodeId]?.attachments ?? [lightboxState.attachment]
                    : []
                }
                activeId={lightboxState?.attachment.id ?? null}
                onSelectAttachment={(att) => {
                  if (!lightboxState) return;
                  setLightboxState({ nodeId: lightboxState.nodeId, attachment: att });
                }}
                onClose={() => setLightboxState(null)}
                onEditSketch={(att) => {
                  if (!lightboxState) return;
                  const targetNodeId = lightboxState.nodeId;
                  setLightboxState(null);
                  openSketch(targetNodeId, att);
                }}
                onDelete={(att) => {
                  if (!lightboxState) return;
                  handleDeleteAttachment(lightboxState.nodeId, att);
                }}
              />

              {/* Etappe 4: Paperless-ngx Document Linker */}
              {paperlessNodeId !== null && (
                <PaperlessLinkModal
                  existingIds={
                    activeDoc.nodes[paperlessNodeId]?.paperlessLinks.map((l) => l.documentId) ?? []
                  }
                  onSelectDocument={(link) => {
                    session.addNodePaperlessLink(paperlessNodeId, link);
                    showToast('Dokument verknüpft');
                  }}
                  onClose={() => setPaperlessNodeId(null)}
                />
              )}

              {/* Etappe 5: History Versions Modal */}
              {historyOpen && (
                <HistoryModal
                  key={activeDoc.id}
                  doc={activeDoc}
                  isMobile={isMobile}
                  unsent={stuckMapIds.has(activeDoc.id)}
                  onRestore={handleRestoreVersion}
                  onBringBack={(version, nodeId) => {
                    session.bringBackBranch(version, nodeId);
                    revealNode(nodeId);
                    showUndoToast('Ast zurückgeholt');
                  }}
                  onClose={() => setHistoryOpen(false)}
                />
              )}

              {/* CrossLink Edit Dialog */}
              {editingCrossLink && (
                <CrossLinkDialog
                  open={true}
                  fromText={activeDoc.nodes[editingCrossLink.fromId]?.text ?? ''}
                  toText={activeDoc.nodes[editingCrossLink.toId]?.text ?? ''}
                  initialLabel={editingCrossLink.label}
                  onSave={(label) => {
                    session.updateCrossLinkEdge(editingCrossLink.id, label);
                    setEditingCrossLink(null);
                  }}
                  onDelete={() => {
                    session.removeCrossLinkEdge(editingCrossLink.id);
                    setEditingCrossLink(null);
                    showUndoToast('Querverbindung entfernt');
                  }}
                  onClose={() => setEditingCrossLink(null)}
                />
              )}

              <SaveProblemDialog
                problem={saveProblemOpen ? saveProblem : null}
                rejectedWith={openMapProblem?.rejectedWith ?? null}
                onSaveAsNew={async () => {
                  const created = await session.saveOpenMapAsNew();
                  setSaveProblemOpen(false);
                  if (!created) return;
                  await handleOpenMap(created.id, { preloaded: created });
                  showToast('Als neue Mindmap gespeichert');
                }}
                onSaveAsFile={() => {
                  downloadAsFreeplane(activeDoc);
                  setSaveProblemOpen(false);
                  showToast('Als Datei gesichert');
                }}
                onDiscard={() => {
                  setSaveProblemOpen(false);
                  session.forgetMap(activeDoc.id);
                  handleGoHome();
                }}
                onLater={() => setSaveProblemOpen(false)}
              />

              {/* HTTP 409 Conflict Resolution Dialog */}
              <ConflictDialog
                open={session.conflictDialogOpen}
                conflict={session.conflict}
                onRefresh={session.refreshConflict}
                onKeepBoth={async () => {
                  const created = await session.resolveConflictKeepBoth();
                  if (created) {
                    showToast('Beide Fassungen gespeichert', {
                      actionLabel: 'Kopie öffnen',
                      onAction: () => {
                        void handleOpenMap(created.id, { preloaded: created });
                      },
                    });
                  }
                }}
                onKeepLocal={async () => {
                  const saved = await session.resolveConflictKeepLocal();
                  if (saved === null) return;
                  showToast(
                    saved
                      ? 'Deine Fassung übernommen'
                      : 'Deine Fassung wird übertragen, sobald der Server erreichbar ist',
                  );
                }}
                onKeepServer={async () => {
                  if (await session.resolveConflictKeepServer()) {
                    showToast('Andere Fassung übernommen. Deine liegt im Papierkorb.');
                  }
                }}
                onLater={() => session.setConflictDialogOpen(false)}
              />
            </>
          )}
        </main>
      )}

      {/* Not tied to the open map: "back" in the browser must not throw a drawing away */}
      {sketchState && (
        <SketchEditorModal
          key={`${sketchState.mapId}/${sketchState.nodeId}`}
          existingSvgUrl={sketchState.url}
          onClose={() => setSketchState(null)}
          onSave={handleSaveSketch}
        />
      )}

      {/* Etappe 5: Global Search across all mindmaps */}
      {globalSearchOpen && (
        <GlobalSearchModal
          initialQuery={globalSearchInitialQuery}
          maps={maps}
          openedIds={openedIds}
          currentMapId={view === 'map' ? session.openingMapId ?? activeDoc?.id ?? null : null}
          onOpenMap={(mapId) => {
            if ((session.openingMapId ?? activeDoc?.id) === mapId && view === 'map') return;
            commitActiveEditIfAny();
            void handleOpenMap(mapId);
          }}
          onSelectResult={(mapId, nodeId) => {
            if (!session.openingMapId && activeDoc?.id === mapId && view === 'map') {
              commitActiveEditIfAny();
              revealNode(nodeId);
            } else {
              void handleOpenMap(mapId, { selectNodeId: nodeId });
            }
          }}
          onClose={() => setGlobalSearchOpen(false)}
        />
      )}

      {quickNotes.dialogOpen && (
        <QuickNotesDialog
          notes={quickNotes.notes}
          onWrite={quickNotes.write}
          onRemove={quickNotes.remove}
          onAdd={quickNotes.addEmpty}
          onClose={() => {
            const written = quickNotes.notes.filter((note) => note.text.trim());
            quickNotes.closeDialog();
            if (written.length > 0) {
              showToast(
                written.every((note) => note.stored)
                  ? 'Notiz gesichert. Wird übertragen, sobald der Server erreichbar ist.'
                  : 'Nicht gesichert. Speicher voll. Lass die App offen.',
              );
            }
          }}
        />
      )}

      {/* Etappe 5: Import & Export Modal */}
      <ImportExportModal
        open={importExportOpen}
        activeDoc={view === 'map' ? activeDoc : null}
        onImportedMap={(created) => {
          updateMapSummaryFromDoc(created);
          showToast(`${Object.keys(created.nodes).length} Knoten importiert`);
          void handleOpenMap(created.id, { preloaded: created });
        }}
        onToast={(msg) => showToast(msg)}
        onClose={() => setImportExportOpen(false)}
      />

      {/* Shortcuts Help Dialog (?) */}
      <ShortcutsDialog
        open={shortcutsOpen}
        onClose={() => setShortcutsOpen(false)}
      />

      {/* Always-mounted live region for VoiceOver / screen readers (S7-03) */}
      <div className="mm-sr-only" role="status" aria-live="polite" aria-atomic="true">
        {liveAnnouncement}
      </div>

      {/* Floating Glass Toast */}
      <Toast
        toast={
          connectNotice ??
          toast ??
          (saveProblemOpen || session.conflictDialogOpen ? null : saveNotice)
        }
        onDismiss={connectNotice ? () => setConnectFromId(null) : dismissToast}
        aboveActionBar={isMobile}
      />
    </div>
  );
}
