import React, {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  NODE_COLOR_IDS,
  findNextNodeByDirection,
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
  deleteAsset,
  deleteMap,
  deleteTrashPermanently,
  getMap,
  listMaps,
  listTrash,
  restoreTrash,
  updateSketchAsset,
  uploadImageAsset,
  type MapSummary,
  type TrashItem,
} from './api/client';
import {
  getLastOpenedMapId,
  getLastUsedColor,
  getSidebarPreference,
  loadMapMeta,
  saveMapMetaFromDoc,
  setLastOpenedMapId,
  setLastUsedColor,
  setSidebarPreference,
  type MapMetaCache,
} from './state/storage';
import { computeEffectiveColors } from './utils/format';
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
import { JUMP_MIN_ZOOM } from './utils/camera';
import { MAX_PASTE_LINES, parsePastedText } from './utils/pasteText';
import { DOCK_BAR_HEIGHT, placeDock } from './utils/dock';
import { StartScreen } from './components/StartScreen';
import { TrashView } from './components/TrashView';
import { Sidebar } from './components/Sidebar';
import { Topbar, type MapViewMode } from './components/Topbar';
import {
  MindmapCanvas,
  type MindmapCanvasHandle,
} from './components/MindmapCanvas';
import { OutlineView } from './components/OutlineView';
import { MobileActionBar } from './components/MobileActionBar';
import { MobileEditorBar } from './components/MobileEditorBar';
import { FormulaToolbar } from './components/FormulaToolbar';
import { FormulaLivePreview } from './components/RichNodeText';
import { hasUnescapedDollar } from './utils/math';
import { SpaceTap } from './utils/spaceTap';
import {
  DesktopContextBar,
  NodeContextMenu,
} from './components/DesktopContextBar';
import { InspectorPanel } from './components/InspectorPanel';
import { ConflictDialog } from './components/ConflictDialog';
import { SaveProblemDialog, type SaveProblem } from './components/SaveProblemDialog';
import { SAVE_PROBLEM_NOTICE } from './state/saveStatusText';
import { downloadAsFreeplane } from './utils/downloadMap';
import { AttachmentLightbox } from './components/AttachmentLightbox';
import { SketchEditorModal } from './components/SketchEditorModal';
import { PaperlessLinkModal } from './components/PaperlessLinkModal';
import { GlobalSearchModal } from './components/GlobalSearchModal';
import { ImportExportModal } from './components/ImportExportModal';
import { HistoryModal } from './components/HistoryModal';
import {
  CanvasSearchBar,
  CrossLinkDialog,
  ShortcutsDialog,
} from './components/Dialogs';
import { Toast, type ToastItem } from './components/Toast';

type AppView = 'home' | 'map' | 'trash';

const QUICK_NOTES_ID = 'schnellnotizen';
const QUICK_NOTES_TITLE = 'Schnellnotizen';

function parseHashRoute(): { view: AppView; mapId: string | null } {
  const hash = window.location.hash || '';
  if (hash === '#/trash') {
    return { view: 'trash', mapId: null };
  }
  const mapMatch = /^#\/map\/([^/?#]+)/.exec(hash);
  if (mapMatch && mapMatch[1]) {
    return { view: 'map', mapId: decodeURIComponent(mapMatch[1]) };
  }
  return { view: 'home', mapId: null };
}

function setHashRoute(view: AppView, mapId?: string | null): void {
  const target =
    view === 'trash'
      ? '#/trash'
      : view === 'map' && mapId
        ? `#/map/${encodeURIComponent(mapId)}`
        : '#/';
  if (window.location.hash !== target) {
    window.history.pushState(null, '', target);
  }
}

export function App(): React.ReactElement {
  const { theme, setTheme } = useTheme();

  const [viewportWidth, setViewportWidth] = useState<number>(() =>
    typeof window !== 'undefined' ? window.innerWidth : 1280,
  );
  const isMobile = viewportWidth < 768;

  const [view, setView] = useState<AppView>(() => parseHashRoute().view);
  const [maps, setMaps] = useState<MapSummary[]>([]);
  const [mapsLoading, setMapsLoading] = useState<boolean>(true);
  const [mapsOffline, setMapsOffline] = useState<boolean>(false);
  const [trashItems, setTrashItems] = useState<TrashItem[]>([]);
  const [trashLoading, setTrashLoading] = useState<boolean>(false);
  const [metaById, setMetaById] = useState<Record<string, MapMetaCache>>({});
  const [lastOpenedMapId, setLastOpenedMapIdState] = useState<string | null>(() =>
    getLastOpenedMapId(),
  );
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
  const [viewMode, setViewMode] = useState<MapViewMode>('mindmap');

  // Etappen 3, 4, 5 modals & upload targets
  const [lightboxState, setLightboxState] = useState<{
    nodeId: string;
    attachment: NodeAttachment;
  } | null>(null);
  const [sketchState, setSketchState] = useState<{
    nodeId: string;
    existingAttachment?: NodeAttachment;
  } | null>(null);
  const [paperlessNodeId, setPaperlessNodeId] = useState<string | null>(null);
  const [globalSearchOpen, setGlobalSearchOpen] = useState<boolean>(false);
  const [globalSearchInitialQuery, setGlobalSearchInitialQuery] = useState<string>('');
  const [importExportOpen, setImportExportOpen] = useState<boolean>(false);
  const [historyOpen, setHistoryOpen] = useState<boolean>(false);

  const imageUploadNodeIdRef = useRef<string | null>(null);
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
  const [editingCrossLink, setEditingCrossLink] = useState<CrossLink | null>(null);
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
  const [searchQuery, setSearchQuery] = useState<string>('');
  const [searchMatchIndex, setSearchMatchIndex] = useState<number>(0);
  const searchTypedAtRef = useRef<number>(0);

  // Toast state
  const [toast, setToast] = useState<ToastItem | null>(null);
  const toastIdRef = useRef<number>(1);
  const editDraftRef = useRef<string>('');
  // Same as editingNodeId, but current within one event: "commit, then add a node" runs before React
  // renders again, and the state would still name the node that was just committed.
  const editingNodeIdRef = useRef<string | null>(null);
  // Set while a node created without text is edited for the first time
  const newNodeRef = useRef<{ previousId: string | null; keepEmpty: boolean } | null>(null);
  const spaceTapRef = useRef(new SpaceTap());

  const beginEdit = useCallback((nodeId: string, draft: string, keepDraft = false) => {
    editingNodeIdRef.current = nodeId;
    newNodeRef.current = null;
    editDraftRef.current = draft;
    setSelectedNodeId(nodeId);
    setEditingInitialText(keepDraft ? draft : null);
    setEditingNodeId(nodeId);
    setEditingDraft(draft);
    setDesktopFormulaBarOpen(hasUnescapedDollar(draft));
  }, []);

  /** previousId is selected again if the new node stays empty. */
  const beginNewNode = useCallback(
    (nodeId: string, previousId: string | null) => {
      beginEdit(nodeId, '', true);
      newNodeRef.current = { previousId, keepEmpty: false };
    },
    [beginEdit],
  );

  const endEdit = useCallback(() => {
    editingNodeIdRef.current = null;
    newNodeRef.current = null;
    setEditingNodeId(null);
    setEditingInitialText(null);
    setEditingDraft('');
    setDesktopFormulaBarOpen(false);
  }, []);
  const canvasRef = useRef<MindmapCanvasHandle | null>(null);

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
    },
    [],
  );

  const dismissToast = useCallback(() => setToast(null), []);
  // Offers to undo the last change, valid only until the next one
  const undoToastIdRef = useRef<number | null>(null);

  const updateMapSummaryFromDoc = useCallback((saved: MindmapDocument) => {
    const meta = saveMapMetaFromDoc(saved);
    setMetaById((prev) => ({ ...prev, [saved.id]: meta }));
    setMaps((prev) => {
      const summary: MapSummary = {
        id: saved.id,
        title: saved.title,
        createdAt: saved.createdAt,
        updatedAt: saved.updatedAt,
        revision: saved.revision,
        nodeCount: Object.keys(saved.nodes).length,
      };
      const idx = prev.findIndex((m) => m.id === saved.id);
      if (idx === -1) {
        return [summary, ...prev];
      }
      const next = [...prev];
      next[idx] = summary;
      next.sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
      return next;
    });
  }, []);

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
    onHide: () => {
      // The editor stays open, the text must not depend on the page coming back
      if (editingNodeIdRef.current) {
        session.saveNodeDraft(editingNodeIdRef.current, editDraftRef.current);
      }
    },
  });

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

  // Track viewport resize
  useEffect(() => {
    const onResize = () => setViewportWidth(window.innerWidth);
    window.addEventListener('resize', onResize);
    return () => window.removeEventListener('resize', onResize);
  }, []);

  // Load maps & trash lists
  const refreshLists = useCallback(async () => {
    setMapsLoading(true);
    try {
      const [fetchedMaps, fetchedTrash] = await Promise.all([
        listMaps(),
        listTrash(),
      ]);
      setMaps(fetchedMaps);
      setTrashItems(fetchedTrash);
      setMapsOffline(false);

      // Load cached metadata and refresh stale entries in background
      const cachedMeta: Record<string, MapMetaCache> = {};
      const staleIds: string[] = [];
      for (const m of fetchedMaps) {
        const cached = loadMapMeta(m.id);
        if (cached) {
          cachedMeta[m.id] = cached;
        }
        if (!cached || cached.revision !== m.revision) {
          staleIds.push(m.id);
        }
      }
      setMetaById((prev) => ({ ...prev, ...cachedMeta }));

      // Refresh up to 12 stale maps lazily in background for task progress & branch color dots
      if (staleIds.length > 0) {
        const batch = staleIds.slice(0, 12);
        void Promise.all(
          batch.map(async (id) => {
            try {
              const full = await getMap(id);
              const meta = saveMapMetaFromDoc(full);
              setMetaById((prev) => ({ ...prev, [id]: meta }));
            } catch {
              /* ignore individual background fetch failure */
            }
          }),
        );
      }
    } catch (err) {
      if (err instanceof ApiNetworkError) {
        setMapsOffline(true);
      }
    } finally {
      setMapsLoading(false);
    }
  }, []);

  const refreshTrash = useCallback(async () => {
    setTrashLoading(true);
    try {
      const items = await listTrash();
      setTrashItems(items);
    } catch {
      /* ignore */
    } finally {
      setTrashLoading(false);
    }
  }, []);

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

  // Open a map by id
  const handleOpenMap = useCallback(
    async (
      mapId: string,
      options?: {
        preloaded?: MindmapDocument;
        selectNodeId?: string;
        startEditing?: boolean;
      },
    ) => {
      commitActiveEditIfAny();
      setView('map');
      setHashRoute('map', mapId);
      setLastOpenedMapId(mapId);
      setLastOpenedMapIdState(mapId);
      setConnectFromId(null);
      setSearchOpen(false);
      setSearchQuery('');
      setContextMenu(null);
      setEditingCrossLink(null);

      const wasOpen = session.doc?.id === mapId;
      setOpenFocusNodeId(options?.startEditing ? null : options?.selectNodeId ?? null);

      const loaded = await session.openMap(mapId, options?.preloaded);
      if (loaded) {
        if (options?.startEditing) {
          const targetNode = options.selectNodeId ?? loaded.rootId;
          beginEdit(targetNode, loaded.nodes[targetNode]?.text ?? '');
        } else if (options?.selectNodeId !== undefined) {
          endEdit();
          if (wasOpen) {
            revealNode(options.selectNodeId);
          } else {
            // A newly opened map is placed on this node by the canvas itself
            session.expandToNode(options.selectNodeId);
            setSelectedNodeId(options.selectNodeId);
          }
        } else {
          // On mobile, leave unselected on initial open so bottom bar shows "+ Ast / Einpassen / Suchen"
          const isNarrow = window.innerWidth < 768;
          setSelectedNodeId(isNarrow ? null : loaded.rootId);
          endEdit();
        }
      }
    },
    [beginEdit, commitActiveEditIfAny, endEdit, revealNode, session],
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

  // Browser back/forward hash navigation
  useEffect(() => {
    const onPopState = () => {
      const route = parseHashRoute();
      if (route.view === 'map' && route.mapId) {
        if (session.doc?.id !== route.mapId || view !== 'map') {
          void handleOpenMap(route.mapId);
        }
      } else if (route.view === 'trash') {
        commitActiveEditIfAny();
        session.closeMap();
        setView('trash');
        void refreshTrash();
      } else {
        commitActiveEditIfAny();
        session.closeMap();
        setView('home');
        void refreshLists();
      }
    };
    window.addEventListener('popstate', onPopState);
    return () => window.removeEventListener('popstate', onPopState);
  }, [commitActiveEditIfAny, handleOpenMap, refreshLists, refreshTrash, session, view]);

  const handleGoHome = useCallback(() => {
    commitActiveEditIfAny();
    setConnectFromId(null);
    setSearchOpen(false);
    setContextMenu(null);
    session.closeMap();
    setView('home');
    setHashRoute('home');
    void refreshLists();
  }, [commitActiveEditIfAny, refreshLists, session]);

  const handleOpenTrash = useCallback(() => {
    commitActiveEditIfAny();
    setConnectFromId(null);
    setSearchOpen(false);
    setContextMenu(null);
    session.closeMap();
    setView('trash');
    setHashRoute('trash');
    void refreshTrash();
  }, [commitActiveEditIfAny, refreshTrash, session]);

  // 1-Tap: Neue Mindmap -> opens canvas with root node immediately in edit mode!
  const handleCreateMap = useCallback(async () => {
    try {
      const created = await createMap({ title: 'Neue Mindmap' });
      updateMapSummaryFromDoc(created);
      await handleOpenMap(created.id, {
        preloaded: created,
        selectNodeId: created.rootId,
        startEditing: true,
      });
    } catch {
      showToast('Neue Mindmap konnte nicht erstellt werden.');
    }
  }, [handleOpenMap, showToast, updateMapSummaryFromDoc]);

  // 1-Tap: Schnellnotiz -> opens/creates "Schnellnotizen", adds a main branch & starts editing!
  const handleQuickNote = useCallback(async () => {
    commitActiveEditIfAny();
    try {
      const existing = maps.find(
        (m) =>
          m.id === QUICK_NOTES_ID ||
          m.title.toLowerCase() === QUICK_NOTES_TITLE.toLowerCase(),
      );

      let targetDoc: MindmapDocument;
      if (existing) {
        const opened = await session.openMap(existing.id);
        if (!opened) return;
        targetDoc = opened;
      } else {
        try {
          targetDoc = await createMap({
            id: QUICK_NOTES_ID,
            title: QUICK_NOTES_TITLE,
          });
        } catch {
          // Might already exist on server even if list wasn't refreshed
          targetDoc = await getMap(QUICK_NOTES_ID);
        }
        updateMapSummaryFromDoc(targetDoc);
        await session.openMap(targetDoc.id, targetDoc);
      }

      setView('map');
      setHashRoute('map', targetDoc.id);
      setLastOpenedMapId(targetDoc.id);
      setLastOpenedMapIdState(targetDoc.id);
      setConnectFromId(null);
      setSearchOpen(false);
      setContextMenu(null);

      const newNodeId = session.addChildNode(targetDoc.rootId, '');
      if (newNodeId) {
        beginNewNode(newNodeId, isMobile ? null : targetDoc.rootId);
        window.setTimeout(() => {
          canvasRef.current?.panToNode(newNodeId);
        }, 60);
      }
    } catch {
      showToast('Schnellnotiz konnte nicht geöffnet werden.');
    }
  }, [
    beginNewNode,
    commitActiveEditIfAny,
    isMobile,
    maps,
    session,
    showToast,
    updateMapSummaryFromDoc,
  ]);

  const handleDeleteMapFromList = useCallback(
    async (map: MapSummary) => {
      commitActiveEditIfAny();
      if (!(await session.flushMap(map.id))) {
        showToast('Noch nicht übertragene Änderungen. Bitte öffne die Mindmap zuerst.');
        return;
      }
      try {
        const trashed = await deleteMap(map.id);
        session.forgetMap(map.id);
        setMaps((prev) => prev.filter((m) => m.id !== map.id));
        setTrashItems((prev) => [trashed, ...prev]);

        if (lastOpenedMapId === map.id) {
          setLastOpenedMapId(null);
          setLastOpenedMapIdState(null);
        }

        if (session.doc?.id === map.id) {
          handleGoHome();
        }

        showToast('In den Papierkorb gelegt', {
          actionLabel: 'Rückgängig',
          onAction: async () => {
            try {
              const restored = await restoreTrash(trashed.id);
              updateMapSummaryFromDoc(restored.map);
              setTrashItems((prev) => prev.filter((t) => t.id !== trashed.id));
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
      lastOpenedMapId,
      session,
      showToast,
      updateMapSummaryFromDoc,
    ],
  );

  const handleDuplicateMap = useCallback(
    async (map: MapSummary) => {
      try {
        await session.flushMap(map.id);
        const source = await getMap(map.id);
        const copy = await createMap({
          title: `${source.title} (Kopie)`,
          map: source,
        });
        updateMapSummaryFromDoc(copy);
        showToast('Mindmap dupliziert');
      } catch {
        showToast('Duplizieren fehlgeschlagen.');
      }
    },
    [session, showToast, updateMapSummaryFromDoc],
  );

  const handleRestoreTrashItem = useCallback(
    async (item: TrashItem) => {
      try {
        const res = await restoreTrash(item.id);
        setTrashItems((prev) => prev.filter((t) => t.id !== item.id));
        updateMapSummaryFromDoc(res.map);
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
    [handleOpenMap, showToast, updateMapSummaryFromDoc],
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

  useEffect(() => {
    const keys = needingDecision.map((m) => `${m.mapId}:${m.status}`);
    setSeenNotices((prev) => (prev.every((k) => keys.includes(k)) ? prev : prev.filter((k) => keys.includes(k))));
  }, [needingDecision]);

  const openMapId = view === 'map' ? session.doc?.id ?? null : null;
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
      if (session.doc?.id === mapId) commitActiveEditIfAny();
      else await handleOpenMap(mapId);
      if (status === 'conflict') session.setConflictDialogOpen(true);
      else setSaveProblemOpen(true);
    },
    [commitActiveEditIfAny, handleOpenMap, session],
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
  const selectedEffectiveColor = useMemo(() => {
    if (!activeDoc || !selectedNodeId) return null;
    return computeEffectiveColors(activeDoc).get(selectedNodeId) ?? null;
  }, [activeDoc, selectedNodeId]);
  const isRootSelected = Boolean(
    activeDoc && selectedNode && selectedNode.id === activeDoc.rootId,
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
      if (!isMobile && hasUnescapedDollar(text)) {
        setDesktopFormulaBarOpen(true);
      }
    },
    [isMobile],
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
        window.setTimeout(() => canvasRef.current?.panToNode(newId), 40);
      }
    },
    [activeDoc, beginNewNode, commitBeforeAdding, selectedNodeId, session],
  );

  const handleAddSibling = useCallback(
    (position: 'after' | 'before' = 'after', nodeId?: string) => {
      const baseId = nodeId ?? selectedNodeId ?? activeDoc?.rootId;
      if (!baseId || !activeDoc?.nodes[baseId] || !commitBeforeAdding()) return;
      const newId = session.addSiblingNode(baseId, position, '');
      if (newId) {
        beginNewNode(newId, selectedNodeId);
        window.setTimeout(() => canvasRef.current?.panToNode(newId), 40);
      }
    },
    [activeDoc, beginNewNode, commitBeforeAdding, selectedNodeId, session],
  );

  const handleDeleteNode = useCallback(
    (nodeId?: string) => {
      if (!activeDoc) return;
      const targetId = nodeId ?? selectedNodeId;
      if (!targetId || targetId === activeDoc.rootId) return;
      endEdit();
      const { nextSelectId, removedChildrenCount } = session.deleteNodeById(targetId);
      setSelectedNodeId(nextSelectId);
      if (removedChildrenCount > 0) {
        showToast(
          `Knoten und ${removedChildrenCount} Unterknoten gelöscht`,
          {
            actionLabel: 'Rückgängig',
            onAction: () => {
              // Another change in the meantime has closed this offer
              if (undoToastIdRef.current !== null) showHistoryStep(session.undo());
            },
          },
        );
        undoToastIdRef.current = toastIdRef.current;
      }
    },
    [activeDoc, endEdit, selectedNodeId, session, showHistoryStep, showToast],
  );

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
      setConnectFromId(fromId);
      showToast('Tippe auf das Ziel', {
        actionLabel: 'Abbrechen',
        onAction: () => setConnectFromId(null),
        persistent: true,
      });
    },
    [showToast],
  );

  const handleCompleteConnect = useCallback(
    (targetNodeId: string) => {
      if (!connectFromId) return;
      const linkId = session.addCrossLinkEdge(connectFromId, targetNodeId, '');
      setConnectFromId(null);
      dismissToast();
      if (linkId) {
        showToast('Querverbindung erstellt');
      } else {
        showToast('Verbindung existiert bereits');
      }
    },
    [connectFromId, dismissToast, session, showToast],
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

  useEffect(() => {
    setSearchMatchIndex(0);
  }, [searchQuery]);

  useEffect(() => {
    if (!activeSearchMatchId || !searchOpen) return;
    // Wait for a pause in typing, otherwise every letter would open other branches
    const pause = Math.max(0, searchTypedAtRef.current + 250 - performance.now());
    const timer = window.setTimeout(() => revealNode(activeSearchMatchId), pause);
    return () => window.clearTimeout(timer);
  }, [activeSearchMatchId, revealNode, searchOpen]);

  // ---------- Etappe 3: Image Upload, Clipboard Paste & Sketch Handlers ----------
  const handleUploadImageFile = useCallback(
    async (nodeId: string, file: File | Blob, sourceLabel = 'Bild angehängt') => {
      if (!activeDoc) return;
      try {
        const res = await uploadImageAsset(activeDoc.id, file);
        session.addNodeAttachment(nodeId, res.attachment);
        showToast(sourceLabel);
      } catch (err) {
        showToast(
          err instanceof Error ? err.message : 'Bild konnte nicht hochgeladen werden.',
        );
      }
    },
    [activeDoc, session, showToast],
  );

  const triggerImagePicker = useCallback((nodeId: string, useCamera: boolean) => {
    imageUploadNodeIdRef.current = nodeId;
    if (useCamera) {
      cameraInputRef.current?.click();
    } else {
      imageInputRef.current?.click();
    }
  }, []);

  const handleDeleteAttachment = useCallback(
    async (nodeId: string, attachment: NodeAttachment) => {
      if (!activeDoc) return;
      session.removeNodeAttachment(nodeId, attachment.id);
      setLightboxState((prev) =>
        prev && prev.attachment.id === attachment.id ? null : prev,
      );
      try {
        await deleteAsset(activeDoc.id, attachment.filename);
      } catch {
        /* non-fatal if already removed or offline */
      }
      showToast('Anhang entfernt');
    },
    [activeDoc, session, showToast],
  );

  /** A dialog that takes over the keyboard. The help and the context menu still allow a few keys. */
  const dialogOpen =
    session.conflictDialogOpen ||
    saveProblemOpen ||
    editingCrossLink !== null ||
    sketchState !== null ||
    paperlessNodeId !== null ||
    globalSearchOpen ||
    importExportOpen ||
    historyOpen ||
    lightboxState !== null;

  const handlePasteText = useCallback(
    (nodeId: string, text: string) => {
      const lines = parsePastedText(text);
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

  // Pasting on a selected node: an image becomes an attachment, each line of text a child
  useEffect(() => {
    if (view !== 'map' || !activeDoc || !selectedNodeId) return;
    const onPaste = (e: ClipboardEvent) => {
      if (editingNodeId !== null || dialogOpen || shortcutsOpen || contextMenu) return;
      const target = e.target as HTMLElement | null;
      if (
        target &&
        (target.tagName === 'INPUT' ||
          target.tagName === 'TEXTAREA' ||
          target.isContentEditable)
      ) {
        return;
      }
      const items = e.clipboardData?.items;
      if (!items) return;
      for (let i = 0; i < items.length; i++) {
        const item = items[i];
        if (item && item.type && item.type.startsWith('image/')) {
          const blob = item.getAsFile();
          if (blob) {
            e.preventDefault();
            void handleUploadImageFile(
              selectedNodeId,
              blob,
              'Bild aus Zwischenablage eingefügt',
            );
            return;
          }
        }
      }
      const text = e.clipboardData?.getData('text/plain');
      if (text) {
        e.preventDefault();
        handlePasteText(selectedNodeId, text);
      }
    };
    window.addEventListener('paste', onPaste);
    return () => window.removeEventListener('paste', onPaste);
  }, [
    activeDoc,
    contextMenu,
    dialogOpen,
    editingNodeId,
    handlePasteText,
    handleUploadImageFile,
    selectedNodeId,
    shortcutsOpen,
    view,
  ]);

  // Global Cmd/Ctrl+K shortcut for global search from any view
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault();
        setGlobalSearchInitialQuery('');
        setGlobalSearchOpen(true);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, []);

  // ---------- Global Keyboard Shortcuts (DESIGN.md §6.4) ----------
  useEffect(() => {
    if (view !== 'map' || !activeDoc) return;
    const inOutline = viewMode === 'outline';

    const spaceTap = spaceTapRef.current;
    const cancelSpaceTap = () => spaceTap.cancel();

    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key !== ' ') cancelSpaceTap();
      const mod = e.metaKey || e.ctrlKey;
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

      if (mod && e.altKey && e.key.toLowerCase() === 'n') {
        e.preventDefault();
        if (e.shiftKey) {
          void handleQuickNote();
        } else {
          void handleCreateMap();
        }
        return;
      }

      if (mod && e.key.toLowerCase() === 'f') {
        e.preventDefault();
        setSearchOpen(true);
        return;
      }

      if (
        inInput ||
        editingNodeId !== null ||
        dialogOpen
      ) {
        return;
      }

      if (e.key === '?' || (e.shiftKey && e.key === '/')) {
        e.preventDefault();
        setShortcutsOpen((v) => !v);
        return;
      }

      if (e.key === 'Escape') {
        if (connectFromId) {
          e.preventDefault();
          setConnectFromId(null);
          dismissToast();
        } else if (searchOpen) {
          e.preventDefault();
          setSearchOpen(false);
          setSearchQuery('');
        } else if (shortcutsOpen) {
          e.preventDefault();
          setShortcutsOpen(false);
        } else if (contextMenu) {
          e.preventDefault();
          setContextMenu(null);
        } else {
          setSelectedNodeId(null);
        }
        return;
      }

      // Typing must not change the node behind the help or a menu
      if (shortcutsOpen || contextMenu) return;

      // A button of the outline reached with the keyboard keeps its own keys
      if (inOutline && target?.closest('button') && (e.key === 'Enter' || e.key === ' ')) return;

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

      // Node-dependent shortcuts
      if (!selectedNodeId || !activeDoc.nodes[selectedNodeId]) {
        // The first key only brings the last selection back, it never changes anything
        const selects = ['Tab', 'Enter', 'F2'].includes(e.key) || /^Arrow|^.$/u.test(e.key);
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

      if (!inOutline && mod && e.key.toLowerCase() === 'l') {
        e.preventDefault();
        handleStartConnect(selectedNodeId);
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

      // Color shortcuts 1-8, 0 = none
      if (!mod && !e.altKey && /^[0-8]$/.test(e.key)) {
        if (selectedNodeId !== activeDoc.rootId) {
          e.preventDefault();
          const num = Number(e.key);
          if (num === 0) {
            handleSetColor(selectedNodeId, null);
          } else {
            const color = NODE_COLOR_IDS[num - 1] ?? null;
            handleSetColor(selectedNodeId, color);
          }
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
    dialogOpen,
    dismissToast,
    editingNodeId,
    handleAddChild,
    handleAddSibling,
    handleCreateMap,
    handleDeleteNode,
    handleQuickNote,
    handleRedo,
    handleSetColor,
    handleStartConnect,
    handleStartEditing,
    handleUndo,
    searchOpen,
    selectedNodeId,
    session,
    shortcutsOpen,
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

  const contextMenuNode =
    contextMenu && activeDoc ? activeDoc.nodes[contextMenu.nodeId] ?? null : null;

  return (
    <div
      className={`mm-app${dockVisible ? ' has-dock' : ''}${dock.inspectorAbove ? ' is-dock-below-inspector' : ''}`}
      style={
        {
          '--mm-dock-x': `${dock.centerX}px`,
          '--mm-dock-max-width': `${dock.maxWidth}px`,
        } as React.CSSProperties
      }
    >
      {view === 'home' && (
        <StartScreen
          maps={maps}
          metaById={metaById}
          trashCount={trashItems.length}
          lastOpenedMapId={lastOpenedMapId}
          loading={mapsLoading}
          offline={mapsOffline}
          theme={theme}
          onSetTheme={setTheme}
          onOpenMap={(id) => void handleOpenMap(id)}
          onCreateMap={() => void handleCreateMap()}
          onQuickNote={() => void handleQuickNote()}
          onDeleteMap={(m) => void handleDeleteMapFromList(m)}
          onDuplicateMap={(m) => void handleDuplicateMap(m)}
          onOpenTrash={handleOpenTrash}
          onOpenShortcuts={() => setShortcutsOpen(true)}
          onOpenGlobalSearch={(q) => {
            setGlobalSearchInitialQuery(q ?? '');
            setGlobalSearchOpen(true);
          }}
          onOpenImportExport={() => setImportExportOpen(true)}
        />
      )}

      {view === 'trash' && (
        <TrashView
          items={trashItems}
          loading={trashLoading}
          onBack={handleGoHome}
          onRestore={handleRestoreTrashItem}
          onDeletePermanent={handleDeleteTrashItemPermanent}
          onEmptyTrash={handleEmptyTrash}
        />
      )}

      {view === 'map' && (
        <main className="mm-workspace">
          {session.loading && !activeDoc && (
            <div className="mm-canvas-placeholder">
              <span>Lade Mindmap…</span>
            </div>
          )}

          {session.loadError && !activeDoc && (
            <div className="mm-canvas-placeholder">
              <p className="mm-empty-title">Mindmap nicht verfügbar</p>
              <p className="mm-empty-desc">{session.loadError}</p>
              <button
                type="button"
                className="mm-btn mm-btn--primary"
                onClick={handleGoHome}
              >
                Zur Übersicht
              </button>
            </div>
          )}

          {activeDoc && (
            <>
              {/* Hidden file inputs for image library & mobile camera (Etappe 3) */}
              <input
                ref={imageInputRef}
                type="file"
                accept="image/*"
                hidden
                onChange={(e) => {
                  const file = e.target.files?.[0];
                  e.target.value = '';
                  const targetNode = imageUploadNodeIdRef.current ?? selectedNodeId;
                  if (file && targetNode) {
                    void handleUploadImageFile(targetNode, file);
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
                  const targetNode = imageUploadNodeIdRef.current ?? selectedNodeId;
                  if (file && targetNode) {
                    void handleUploadImageFile(targetNode, file, 'Foto angehängt');
                  }
                }}
              />

              {viewMode === 'mindmap' ? (
                <MindmapCanvas
                  ref={canvasRef}
                  doc={activeDoc}
                  selectedNodeId={selectedNodeId}
                  editingNodeId={editingNodeId}
                  editingInitialText={editingInitialText}
                  selectedLinkId={editingCrossLink?.id ?? null}
                  connectFromId={connectFromId}
                  openFocusNodeId={openFocusNodeId === selectedNodeId ? openFocusNodeId : null}
                  searchMatchIds={searchMatchSet}
                  activeSearchMatchId={activeSearchMatchId}
                  isMobile={isMobile}
                  sidebarOpen={!isMobile && sidebarOpen}
                  inspectorOpen={!isMobile && inspectorOpen}
                  onSelectNode={(id) => {
                    setContextMenu(null);
                    setSelectedNodeId(id);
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
                  onCompleteConnect={handleCompleteConnect}
                  onSelectLink={(link) => setEditingCrossLink(link)}
                  onOpenAttachment={(nodeId, attachment) =>
                    setLightboxState({ nodeId, attachment })
                  }
                  onNodeContextMenu={(nodeId, x, y) => {
                    setSelectedNodeId(nodeId);
                    setContextMenu({ nodeId, x, y });
                  }}
                  onMeasuredSizes={session.applyMeasuredSizes}
                  onZoomChange={setZoom}
                  getDockHeight={getDockHeight}
                />
              ) : (
                <OutlineView
                  doc={activeDoc}
                  selectedNodeId={selectedNodeId}
                  editingNodeId={editingNodeId}
                  editingInitialText={editingInitialText}
                  sidebarOpen={!isMobile && sidebarOpen}
                  inspectorOpen={!isMobile && inspectorOpen}
                  isMobile={isMobile}
                  onSelectNode={(id) => setSelectedNodeId(id)}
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
                  onOpenAttachment={(nodeId, attachment) =>
                    setLightboxState({ nodeId, attachment })
                  }
                />
              )}

              {/* Desktop Collapsible Glass Sidebar */}
              {!isMobile && (
                <Sidebar
                  open={sidebarOpen}
                  maps={maps}
                  metaById={metaById}
                  activeMapId={activeDoc.id}
                  trashCount={trashItems.length}
                  onSelectMap={(id) => void handleOpenMap(id)}
                  onCreateMap={() => void handleCreateMap()}
                  onQuickNote={() => void handleQuickNote()}
                  onDeleteMap={(m) => void handleDeleteMapFromList(m)}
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
                title={activeDoc.title}
                saveStatus={session.saveStatus}
                lastSavedAt={session.lastSavedAt}
                canUndo={session.canUndo}
                canRedo={session.canRedo}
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
                onChangeViewMode={(mode) => {
                  commitActiveEditIfAny();
                  setViewMode(mode);
                }}
                onRenameTitle={session.renameMapTitle}
                onUndo={handleUndo}
                onRedo={handleRedo}
                onZoomIn={() => canvasRef.current?.zoomIn()}
                onZoomOut={() => canvasRef.current?.zoomOut()}
                onSetZoom={(z) => canvasRef.current?.setZoom(z)}
                onFitView={() => canvasRef.current?.fitView(true)}
                onSetTheme={setTheme}
                onOpenShortcuts={() => setShortcutsOpen(true)}
                onOpenSearch={() => setSearchOpen(true)}
                onOpenGlobalSearch={() => {
                  setGlobalSearchInitialQuery('');
                  setGlobalSearchOpen(true);
                }}
                onOpenImportExport={() => setImportExportOpen(true)}
                onOpenHistory={() => setHistoryOpen(true)}
                onOpenTrash={handleOpenTrash}
                onOpenSaveProblem={() => void showSaveProblem(activeDoc.id, session.saveStatus)}
                onStatusTap={(msg) => showToast(msg)}
              />

              {/* In-Map Search Overlay */}
              <CanvasSearchBar
                open={searchOpen}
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
                onPrev={() =>
                  setSearchMatchIndex((i) =>
                    searchMatches.length > 0
                      ? (i - 1 + searchMatches.length) % searchMatches.length
                      : 0,
                  )
                }
                onNext={() =>
                  setSearchMatchIndex((i) =>
                    searchMatches.length > 0 ? (i + 1) % searchMatches.length : 0,
                  )
                }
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
                    canAdd={
                      editingNodeId === null || newNodeRef.current === null || editingDraft.trim() !== ''
                    }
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
                      if (selectedNode) setContextMenu({ nodeId: selectedNode.id, x, y, above: true });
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
                  onAttachImage={() => triggerImagePicker(contextMenuNode.id, false)}
                  onDrawSketch={() => setSketchState({ nodeId: contextMenuNode.id })}
                  onLinkPaperless={() => setPaperlessNodeId(contextMenuNode.id)}
                  onOpenInspector={() => setInspectorOpen(true)}
                  onDuplicate={() => handleDuplicateNode(contextMenuNode.id)}
                  onDelete={() => handleDeleteNode(contextMenuNode.id)}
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
                    onClose={() => setInspectorOpen(false)}
                    onSetColor={handleSetColor}
                    onToggleTask={(id) => session.toggleNodeTaskFlag(id)}
                    onToggleChecked={(id) => session.toggleTaskCheckedFlag(id)}
                    onToggleCollapse={(id) => session.toggleCollapseNode(id)}
                    onSetNote={(id, note) => session.setNodeNoteText(id, note)}
                    onStartConnect={handleStartConnect}
                    onEditCrossLink={(link) => setEditingCrossLink(link)}
                    onDeleteCrossLink={(linkId) => session.removeCrossLinkEdge(linkId)}
                    onPickImage={(id) => triggerImagePicker(id, false)}
                    onPickCamera={(id) => triggerImagePicker(id, true)}
                    onNewSketch={(id) => setSketchState({ nodeId: id })}
                    onOpenAttachment={(nodeId, attachment) =>
                      setLightboxState({ nodeId, attachment })
                    }
                    onEditSketch={(nodeId, attachment) =>
                      setSketchState({ nodeId, existingAttachment: attachment })
                    }
                    onDeleteAttachment={(nodeId, attachment) =>
                      void handleDeleteAttachment(nodeId, attachment)
                    }
                    onOpenPaperless={(id) => setPaperlessNodeId(id)}
                    onRemovePaperlessLink={(nodeId, docId) => {
                      session.removeNodePaperlessLink(nodeId, docId);
                      showToast('Dokument-Verknüpfung entfernt');
                    }}
                  />
                </div>
              )}

              {/* Mobile Floating Bottom Action Bar */}
              {isMobile && viewMode === 'mindmap' && (
                <MobileActionBar
                  visible={editingNodeId === null}
                  selectedNode={selectedNode}
                  isRootSelected={isRootSelected}
                  canUndo={session.canUndo}
                  canRedo={session.canRedo}
                  lastUsedColor={lastUsedColor}
                  onUndo={handleUndo}
                  onRedo={handleRedo}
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
                  onStartConnect={() => {
                    if (selectedNode) handleStartConnect(selectedNode.id);
                  }}
                  onPickImage={() => {
                    if (selectedNode) triggerImagePicker(selectedNode.id, false);
                  }}
                  onPickCamera={() => {
                    if (selectedNode) triggerImagePicker(selectedNode.id, true);
                  }}
                  onDrawSketch={() => {
                    if (selectedNode) setSketchState({ nodeId: selectedNode.id });
                  }}
                  onLinkPaperless={() => {
                    if (selectedNode) setPaperlessNodeId(selectedNode.id);
                  }}
                  onDuplicate={() => handleDuplicateNode()}
                  onDelete={() => handleDeleteNode()}
                  onFitView={() => canvasRef.current?.fitView(true)}
                  onOpenSearch={() => setSearchOpen(true)}
                />
              )}

              {/* Mobile Floating Editor Bar above Virtual Keyboard */}
              {isMobile && viewMode === 'mindmap' && (
                <MobileEditorBar
                  visible={editingNodeId !== null}
                  hasTask={Boolean(
                    editingNodeId && activeDoc.nodes[editingNodeId]?.task !== null,
                  )}
                  editingDraft={editingDraft}
                  onInsertSnippet={(snippet) =>
                    canvasRef.current?.insertFormulaSnippet(snippet)
                  }
                  onAddChild={() => handleAddChild(editingNodeId ?? undefined)}
                  onAddSibling={() => handleAddSibling('after')}
                  onToggleTask={() => {
                    if (editingNodeId) session.toggleNodeTaskFlag(editingNodeId);
                  }}
                  onDone={() => commitActiveEditIfAny()}
                />
              )}

              {/* Etappe 3: Attachment Lightbox */}
              <AttachmentLightbox
                mapId={activeDoc.id}
                attachment={lightboxState?.attachment ?? null}
                onClose={() => setLightboxState(null)}
                onEditSketch={(att) => {
                  if (!lightboxState) return;
                  const targetNodeId = lightboxState.nodeId;
                  setLightboxState(null);
                  setSketchState({ nodeId: targetNodeId, existingAttachment: att });
                }}
                onDelete={(att) => {
                  if (!lightboxState) return;
                  void handleDeleteAttachment(lightboxState.nodeId, att);
                }}
              />

              {/* Etappe 3: Finger / Apple Pencil SVG Sketch Editor */}
              <SketchEditorModal
                open={sketchState !== null}
                existingSvgUrl={
                  sketchState?.existingAttachment
                    ? assetUrl(
                        activeDoc.id,
                        sketchState.existingAttachment.filename,
                        Date.now(),
                      )
                    : null
                }
                onClose={() => setSketchState(null)}
                onSave={async (svg, width, height) => {
                  if (!sketchState) return;
                  if (sketchState.existingAttachment) {
                    await updateSketchAsset(
                      activeDoc.id,
                      sketchState.existingAttachment.filename,
                      svg,
                    );
                    session.touchNodeAttachment(
                      sketchState.nodeId,
                      sketchState.existingAttachment.id,
                    );
                    showToast('Skizze aktualisiert');
                  } else {
                    const res = await createSketchAsset(
                      activeDoc.id,
                      svg,
                      width,
                      height,
                      'Skizze',
                    );
                    session.addNodeAttachment(sketchState.nodeId, res.attachment);
                    showToast('Skizze angehängt');
                  }
                  setSketchState(null);
                }}
              />

              {/* Etappe 4: Paperless-ngx Document Linker */}
              <PaperlessLinkModal
                open={paperlessNodeId !== null}
                existingIds={
                  paperlessNodeId
                    ? (activeDoc.nodes[paperlessNodeId]?.paperlessLinks.map(
                        (l) => l.documentId,
                      ) ?? [])
                    : []
                }
                onSelectDocument={(link) => {
                  if (!paperlessNodeId) return;
                  session.addNodePaperlessLink(paperlessNodeId, link);
                  showToast('Dokument verknüpft');
                }}
                onClose={() => setPaperlessNodeId(null)}
              />

              {/* Etappe 5: History Versions Modal */}
              <HistoryModal
                open={historyOpen}
                mapId={activeDoc.id}
                mapTitle={activeDoc.title}
                onRestored={(restored) => {
                  session.replaceFromServer(restored);
                  showToast(`Stand #${restored.revision} wiederhergestellt`);
                }}
                onClose={() => setHistoryOpen(false)}
              />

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
                    showToast('Querverbindung gelöscht');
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
                  showToast(
                    saved
                      ? 'Deine Fassung übernommen'
                      : 'Deine Fassung wird übertragen, sobald der Server erreichbar ist',
                  );
                }}
                onKeepServer={async () => {
                  await session.resolveConflictKeepServer();
                  showToast('Andere Fassung übernommen. Deine liegt im Papierkorb.');
                }}
                onLater={() => session.setConflictDialogOpen(false)}
              />
            </>
          )}
        </main>
      )}

      {/* Etappe 5: Global Search across all mindmaps */}
      <GlobalSearchModal
        open={globalSearchOpen}
        initialQuery={globalSearchInitialQuery}
        onSelectResult={(mapId, nodeId) => {
          if (activeDoc?.id === mapId && view === 'map') {
            commitActiveEditIfAny();
            revealNode(nodeId);
          } else {
            void handleOpenMap(mapId, { selectNodeId: nodeId });
          }
        }}
        onClose={() => setGlobalSearchOpen(false)}
      />

      {/* Etappe 5: Import & Export Modal */}
      <ImportExportModal
        open={importExportOpen}
        activeDoc={view === 'map' ? activeDoc : null}
        onImportedMap={(created) => {
          updateMapSummaryFromDoc(created);
          showToast('Mindmap importiert');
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

      {/* Floating Glass Toast */}
      <Toast
        toast={toast ?? (saveProblemOpen || session.conflictDialogOpen ? null : saveNotice)}
        onDismiss={dismissToast}
        aboveActionBar={isMobile && (view === 'map' || view === 'home')}
      />
    </div>
  );
}
