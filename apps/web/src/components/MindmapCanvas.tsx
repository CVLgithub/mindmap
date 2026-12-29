import React, {
  forwardRef,
  useCallback,
  useEffect,
  useImperativeHandle,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  formatNodeAccessibleLabel,
  getAllTaskProgress,
  getHiddenDescendantCount,
  getNodeSiblingPosition,
  getVisibleNodeIds,
  isDescendant,
  type CrossLink,
  type MindmapDocument,
  type MindmapNode,
  type NodeAttachment,
  type NodeColorId,
  type Size,
  type TaskProgress,
} from '@mindmap/core';
import { assetUrl } from '../api/client';
import {
  computeEffectiveColors,
  computeNodeDepths,
  formatNotePreview,
  getBranchColorClass,
} from '../utils/format';
import {
  MIN_ZOOM,
  anchorOf,
  cameraAt,
  clampManualZoom,
  clampZoom,
  computeFitCamera,
  revealNode,
  stepZoomIn,
  stepZoomOut,
  waitForNodeFonts,
  type CameraState,
  type CanvasInsets,
  type ScreenArea,
  type ViewAnchor,
  wheelPixels,
  wheelZoomFactor,
} from '../utils/camera';
import { isWindowBlur } from '../utils/editorBlur';
import {
  applyFormulaSnippet,
  hasDisplayMath,
  hasMathSegments,
  type FormulaSnippet,
} from '../utils/math';
import {
  isKeyboardOpen,
  isLowScreen,
  safeArea,
  visibleBottom,
  watchVisibleArea,
} from '../utils/screen';
import { loadMapView } from '../state/storage';
import type { ImageUpload } from '../state/useImageUploads';
import { UploadTiles } from './UploadTiles';
import { RichNodeText } from './RichNodeText';
import { IconCheck, IconDocument, IconNote } from './Icons';

export interface MindmapCanvasHandle {
  fitView: (animate?: boolean) => void;
  focus: () => void;
  zoomIn: () => void;
  zoomOut: () => void;
  setZoom: (nextZoom: number) => void;
  panToNode: (nodeId: string, options?: { minZoom?: number }) => void;
  insertFormulaSnippet: (snippet: FormulaSnippet) => void;
  /** What is visible, to open the map there again. null while the map is still being placed. */
  getView: () => ViewAnchor | null;
  /** `source`: pass the newest document when calling while rendering, before the canvas has it. */
  getNodeScreenRect: (nodeId: string, source?: MindmapDocument) => {
    left: number;
    top: number;
    right: number;
    bottom: number;
    centerX: number;
  } | null;
}

export interface MindmapCanvasProps {
  doc: MindmapDocument;
  selectedNodeId: string | null;
  editingNodeId: string | null;
  editingInitialText: string | null;
  selectedLinkId: string | null;
  connectFromId: string | null;
  /** Node to center instead of the whole map when a map opens (e.g. a search hit). */
  openFocusNodeId: string | null;
  searchMatchIds: Set<string>;
  activeSearchMatchId: string | null;
  isMobile: boolean;
  sidebarOpen: boolean;
  inspectorOpen: boolean;
  onSelectNode: (nodeId: string | null) => void;
  onStartEditing: (nodeId: string, replaceWithChar?: string) => void;
  onCommitEdit: (nodeId: string, text: string) => void;
  onSaveDraft: (nodeId: string, text: string) => void;
  onAddChild: (parentId: string) => void;
  onEditDraftChange?: (text: string) => void;
  onToggleChecked: (nodeId: string) => void;
  onToggleCollapse: (nodeId: string) => void;
  onMoveNode: (
    nodeId: string,
    newParentId: string,
    insertIndex?: number,
    side?: 'left' | 'right',
  ) => void;
  onCompleteConnect: (targetNodeId: string) => void;
  onSelectLink: (link: CrossLink) => void;
  /** Images on their way to the server, by node. */
  uploads: ReadonlyMap<string, ImageUpload[]>;
  onOpenAttachment: (nodeId: string, attachment: NodeAttachment) => void;
  /** On the iPhone, elsewhere the note is in the inspector. */
  onOpenNote?: (nodeId: string) => void;
  onNodeContextMenu: (nodeId: string, x: number, y: number) => void;
  onMeasuredSizes: (updates: Array<{ id: string; size: Size }>) => void;
  onZoomChange: (zoom: number) => void;
  onInteractingChange?: (interacting: boolean) => void;
  /** Height of the bar docked at the bottom on desktop. */
  getDockHeight: () => number;
  /** iPhone: bars above the keyboard, only there while a node is edited. */
  editorStackRef: React.RefObject<HTMLDivElement>;
  onCameraChange?: (camera: CameraState) => void;
}

/** Upper limit for keeping a just opened map hidden while fonts load. */
const OPEN_MAX_WAIT_MS = 400;
/** The keyboard comes within this time, or there is a real one. */
const KEYBOARD_WAIT_MS = 350;
/** Between the bars and the keyboard, see .mm-mobile-editor-stack. */
const EDITOR_STACK_GAP = 8;

function getCrossLinkGeometry(
  from: MindmapNode,
  to: MindmapNode,
  rootNode: MindmapNode | null,
): {
  d: string;
  midX: number;
  midY: number;
  arrowPoints: string;
  p0x: number;
  p0y: number;
  p3x: number;
  p3y: number;
} {
  // Always anchor on the free top or bottom center of nodes (left/right edges hold tree branches)
  const rootX = rootNode ? rootNode.position.x : 0;
  const rootY = rootNode ? rootNode.position.y : 0;
  const rootTop = rootNode ? rootNode.position.y - rootNode.size.height / 2 : -28;
  const rootBottom = rootNode ? rootNode.position.y + rootNode.size.height / 2 : 28;

  const bothBelowRoot = from.position.y > rootY + 32 && to.position.y > rootY + 32;
  const archDown = bothBelowRoot;

  const p0x = from.position.x;
  const p0y = archDown
    ? from.position.y + from.size.height / 2
    : from.position.y - from.size.height / 2;

  const p3x = to.position.x;
  const p3y = archDown
    ? to.position.y + to.size.height / 2
    : to.position.y - to.size.height / 2;

  const dist = Math.hypot(p3x - p0x, p3y - p0y);
  const arch = Math.max(64, dist * 0.22);

  // Check if horizontal span crosses over the root node so the arch cleanly clears root
  const crossesRootX =
    (p0x <= rootX && p3x >= rootX) || (p3x <= rootX && p0x >= rootX);

  let ctrlY: number;
  if (archDown) {
    const base = crossesRootX ? Math.max(p0y, p3y, rootBottom) : Math.max(p0y, p3y);
    ctrlY = base + arch;
  } else {
    const base = crossesRootX ? Math.min(p0y, p3y, rootTop) : Math.min(p0y, p3y);
    ctrlY = base - arch;
  }

  const p1x = p0x;
  const p1y = ctrlY;
  const p2x = p3x;
  const p2y = ctrlY;

  // Midpoint at t = 0.5 on cubic Bezier
  const midX = 0.125 * p0x + 0.375 * p1x + 0.375 * p2x + 0.125 * p3x;
  const midY = 0.125 * p0y + 0.375 * p1y + 0.375 * p2y + 0.125 * p3y;

  // Tangent at t = 1 is along (p3 - p2)
  const tx = p3x - p2x;
  const ty = p3y - p2y;
  const tLen = Math.hypot(tx, ty) || 1;
  const ux = tx / tLen;
  const uy = ty / tLen;
  const arrowLen = 8;
  const arrowHalf = 4.2;
  const ax1 = p3x - ux * arrowLen - uy * arrowHalf;
  const ay1 = p3y - uy * arrowLen + ux * arrowHalf;
  const ax2 = p3x - ux * arrowLen + uy * arrowHalf;
  const ay2 = p3y - uy * arrowLen - ux * arrowHalf;

  return {
    d: `M ${p0x} ${p0y} C ${p1x} ${p1y} ${p2x} ${p2y} ${p3x} ${p3y}`,
    midX,
    midY,
    arrowPoints: `${ax1},${ay1} ${p3x},${p3y} ${ax2},${ay2}`,
    p0x,
    p0y,
    p3x,
    p3y,
  };
}

interface DragState {
  nodeId: string;
  ghostX: number;
  ghostY: number;
  dropTargetId: string | null;
  insertParentId: string | null;
  insertIndex: number | null;
  insertLine: { x: number; y: number; width: number } | null;
  targetSide?: 'left' | 'right';
}

const EMPTY_NODE_LABEL = 'Neuer Knoten';

/* ================= Memoized Node Card ================= */
interface NodeCardProps {
  mapId: string;
  node: MindmapNode;
  uploads: ImageUpload[] | undefined;
  depth: number;
  effectiveColor: NodeColorId | null;
  progress: TaskProgress;
  hiddenCount: number;
  ariaLabel: string;
  posInSet: number;
  setSize: number;
  isSelected: boolean;
  isEditing: boolean;
  editingInitialText: string | null;
  isDropTarget: boolean;
  isDragging: boolean;
  isSearchMatch: boolean;
  isActiveSearchMatch: boolean;
  isMobile: boolean;
  onPointerDownNode: (e: React.PointerEvent, nodeId: string) => void;
  onContextMenuNode: (e: React.MouseEvent, nodeId: string) => void;
  onToggleChecked: (nodeId: string) => void;
  onToggleCollapse: (nodeId: string) => void;
  onOpenAttachment: (nodeId: string, attachment: NodeAttachment) => void;
  /** On the iPhone, elsewhere the note is in the inspector. */
  onOpenNote?: (nodeId: string) => void;
  onCommitEdit: (nodeId: string, text: string) => void;
  onSaveDraft: (nodeId: string, text: string) => void;
  onAddChild: (parentId: string) => void;
  onEditDraftChange?: (text: string) => void;
  registerNodeElement: (nodeId: string, el: HTMLDivElement | null) => void;
  onSyncSize: (nodeId: string) => void;
  registerEditorActions: (
    actions: { insertSnippet: (snippet: FormulaSnippet) => void } | null,
  ) => void;
}

function NoteIcon({
  preview,
  onOpen,
}: {
  preview: string;
  onOpen?: () => void;
}): React.ReactElement {
  const title = preview || 'Notiz vorhanden';
  if (!onOpen) {
    return (
      <span className="mm-node-note-icon" title={title} aria-label="Notiz vorhanden">
        <IconNote size={13} />
      </span>
    );
  }
  return (
    <button
      type="button"
      className="mm-node-note-icon"
      title={title}
      aria-label="Notiz öffnen"
      onPointerDown={(e) => e.stopPropagation()}
      onClick={(e) => {
        e.stopPropagation();
        onOpen();
      }}
    >
      <IconNote size={13} />
    </button>
  );
}

const NodeCard = React.memo(function NodeCard({
  mapId,
  node,
  uploads,
  depth,
  effectiveColor,
  progress,
  hiddenCount,
  ariaLabel,
  posInSet,
  setSize,
  isSelected,
  isEditing,
  editingInitialText,
  isDropTarget,
  isDragging,
  isSearchMatch,
  isActiveSearchMatch,
  isMobile,
  onPointerDownNode,
  onContextMenuNode,
  onToggleChecked,
  onToggleCollapse,
  onOpenAttachment,
  onOpenNote,
  onCommitEdit,
  onSaveDraft,
  onAddChild,
  onEditDraftChange,
  registerNodeElement,
  onSyncSize,
  registerEditorActions,
}: NodeCardProps): React.ReactElement {
  const [draft, setDraft] = useState(node.text);
  const draftRef = useRef(node.text);
  const textareaRef = useRef<HTMLTextAreaElement | null>(null);
  const committedRef = useRef(false);
  const onEditDraftChangeRef = useRef(onEditDraftChange);

  draftRef.current = draft;
  onEditDraftChangeRef.current = onEditDraftChange;

  // Start editing only when isEditing turns true. Re-running on later renders would reset the draft
  // while typing. Runs before paint and without a timer, so the very next key press lands in the field.
  useLayoutEffect(() => {
    if (isEditing) {
      committedRef.current = false;
      const startVal =
        editingInitialText !== null ? editingInitialText : node.text;
      setDraft(startVal);
      draftRef.current = startVal;
      onEditDraftChangeRef.current?.(startVal);

      registerEditorActions({
        insertSnippet: (snippet: FormulaSnippet) => {
          const ta = textareaRef.current;
          const current = draftRef.current;
          const selStart = ta ? ta.selectionStart : current.length;
          const selEnd = ta ? ta.selectionEnd : current.length;
          const { nextText, nextCursor } = applyFormulaSnippet(
            current,
            selStart,
            selEnd,
            snippet,
          );
          draftRef.current = nextText;
          setDraft(nextText);
          onEditDraftChangeRef.current?.(nextText);
          window.requestAnimationFrame(() => {
            const input = textareaRef.current;
            if (!input) return;
            input.focus({ preventScroll: true });
            input.setSelectionRange(nextCursor, nextCursor);
          });
        },
      });

      const ta = textareaRef.current;
      if (ta) {
        // Set the value directly: the state update above only reaches the field after the selection is made
        ta.value = startVal;
        ta.focus({ preventScroll: true });
        if (editingInitialText !== null) {
          ta.setSelectionRange(startVal.length, startVal.length);
        } else {
          ta.select();
        }
      }
      return () => registerEditorActions(null);
    }
    return undefined;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isEditing]);

  // Bring the node's size in the document in line before painting, so neither the text nor the children
  // move: while typing, and after a commit, which only leaves an estimated size in the document.
  const mountedRef = useRef(false);
  useLayoutEffect(() => {
    const ta = textareaRef.current;
    if (ta) {
      ta.style.height = 'auto';
      ta.style.height = `${ta.scrollHeight}px`;
    }
    // The ResizeObserver measures newly mounted nodes in one batch
    if (mountedRef.current) onSyncSize(node.id);
    mountedRef.current = true;
  }, [draft, isEditing, node.id, node.size, onSyncSize]);

  const commit = useCallback(
    (value: string) => {
      if (committedRef.current) return;
      committedRef.current = true;
      onCommitEdit(node.id, value);
    },
    [node.id, onCommitEdit],
  );

  const tierClass =
    depth === 0
      ? 'mm-node--root'
      : depth === 1
        ? 'mm-node--branch'
        : 'mm-node--sub';

  const colorClass = getBranchColorClass(effectiveColor);
  const hasOwnSubColor = depth >= 2 && node.color !== null;
  const isDone = Boolean(node.task && node.task.checked);
  const allDescDone = progress.total > 0 && progress.done === progress.total;
  const isLeft = node.side === 'left';
  const nodeHasMath = useMemo(() => hasMathSegments(node.text), [node.text]);
  const nodeHasDisplayMath = useMemo(() => hasDisplayMath(node.text), [node.text]);

  const classNames = [
    'mm-node',
    tierClass,
    colorClass,
    hasOwnSubColor ? 'mm-node--sub-accent' : '',
    nodeHasMath ? 'mm-node--has-math' : '',
    nodeHasDisplayMath ? 'mm-node--has-display-math' : '',
    isSelected ? 'is-selected' : '',
    isEditing ? 'is-editing' : '',
    isDropTarget ? 'is-drop-target' : '',
    isDragging ? 'is-dragging' : '',
    isDone ? 'is-done' : '',
    isSearchMatch ? 'is-search-match' : '',
    isActiveSearchMatch ? 'is-search-active' : '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <div
      ref={(el) => registerNodeElement(node.id, el)}
      id={`mm-node-${node.id}`}
      data-node-id={node.id}
      role="treeitem"
      aria-label={ariaLabel}
      aria-level={depth + 1}
      aria-posinset={posInSet}
      aria-setsize={setSize}
      aria-selected={isSelected}
      aria-expanded={node.childIds.length > 0 ? !node.collapsed : undefined}
      aria-checked={node.task ? node.task.checked : undefined}
      className={classNames}
      style={{
        transform: `translate3d(${node.position.x}px, ${node.position.y}px, 0) translate(-50%, -50%)`,
      }}
      onPointerDown={(e) => onPointerDownNode(e, node.id)}
      onContextMenu={(e) => onContextMenuNode(e, node.id)}
    >
      <div className="mm-node-inner">
        {node.task !== null && (
          <button
            type="button"
            className={`mm-node-checkbox${node.task.checked ? ' is-checked' : ''}`}
            aria-label={
              node.task.checked ? 'Als offen markieren' : 'Als erledigt markieren'
            }
            aria-pressed={node.task.checked}
            onPointerDown={(e) => e.stopPropagation()}
            onClick={(e) => {
              e.stopPropagation();
              onToggleChecked(node.id);
            }}
          >
            <span className="mm-node-checkbox-box">
              {node.task.checked && (
                <svg
                  viewBox="0 0 14 14"
                  width="12"
                  height="12"
                  className="mm-node-checkbox-svg"
                  aria-hidden="true"
                >
                  <path
                    d="M2.5 7.2l3 3 6-6.2"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="2.1"
                    strokeLinecap="round"
                    strokeLinejoin="round"
                  />
                </svg>
              )}
            </span>
          </button>
        )}

        <div className="mm-node-content">
          {isEditing ? (
            <div className="mm-node-editor">
              {/* Same text in the same style: gives the field the size of the displayed text */}
              <div className="mm-node-text mm-node-editor-mirror" aria-hidden="true">
                {draft || (editingInitialText === null && !node.text ? EMPTY_NODE_LABEL : '')}
                {'\u200b'}
              </div>
              <textarea
                ref={textareaRef}
                className="mm-node-textarea"
                value={draft}
                rows={1}
                enterKeyHint={isMobile ? 'done' : 'enter'}
                aria-label="Knotentext bearbeiten"
                onPointerDown={(e) => e.stopPropagation()}
                onChange={(e) => {
                  setDraft(e.target.value);
                  onEditDraftChange?.(e.target.value);
                }}
                onBlur={(e) => {
                  if (isWindowBlur(e.currentTarget)) onSaveDraft(node.id, draft);
                  else commit(draft);
                }}
                onKeyDown={(e) => {
                  e.stopPropagation();
                  if (e.key === 'Tab' && !e.shiftKey) {
                    e.preventDefault();
                    onAddChild(node.id); // commits this text first
                  } else if (
                    e.key === 'Escape' ||
                    e.key === 'Tab' ||
                    (e.key === 'Enter' && !e.shiftKey)
                  ) {
                    e.preventDefault();
                    commit(draft);
                  }
                }}
              />
            </div>
          ) : (
            <RichNodeText text={node.text} placeholder={EMPTY_NODE_LABEL} />
          )}
        </div>

        {node.note && node.note.trim().length > 0 && (
          <NoteIcon
            preview={formatNotePreview(node.note)}
            onOpen={onOpenNote && (() => onOpenNote(node.id))}
          />
        )}

        {progress.total > 0 && (
          <span
            className={`mm-progress-pill mm-node-progress${allDescDone ? ' mm-progress-pill--done' : ''}`}
            aria-label={`${progress.done} von ${progress.total} erledigt`}
          >
            {allDescDone && <IconCheck size={10} />}
            <span>
              {progress.done}/{progress.total}
            </span>
          </span>
        )}
      </div>

      {/* Etappe 3: Attachment Thumbnails (Images & SVG Sketches) */}
      {(node.attachments.length > 0 || uploads) && (
        <div
          className="mm-node-attachments"
          onPointerDown={(e) => e.stopPropagation()}
        >
          {node.attachments.map((att) => {
            const isSketch = att.type === 'sketch' || att.mimeType === 'image/svg+xml';
            return (
              <button
                key={att.id}
                type="button"
                className={`mm-node-thumb${isSketch ? ' mm-node-thumb--sketch' : ''}`}
                title={att.alt || (isSketch ? 'Skizze ansehen' : 'Bild ansehen')}
                aria-label={att.alt || (isSketch ? 'Skizze öffnen' : 'Bild öffnen')}
                onClick={(e) => {
                  e.stopPropagation();
                  onOpenAttachment(node.id, att);
                }}
              >
                <img
                  src={assetUrl(mapId, att.filename, att.createdAt)}
                  alt={att.alt || att.filename}
                  loading="lazy"
                  draggable={false}
                />
              </button>
            );
          })}
          {uploads && <UploadTiles uploads={uploads} />}
        </div>
      )}

      {/* Etappe 4: Paperless-ngx Document Chips */}
      {node.paperlessLinks.length > 0 && (
        <div
          className="mm-node-paperless"
          onPointerDown={(e) => e.stopPropagation()}
        >
          {node.paperlessLinks.map((pl) => (
            <a
              key={pl.documentId}
              href={`https://paperless.pi/documents/${pl.documentId}/details`}
              target="_blank"
              rel="noopener noreferrer"
              className="mm-node-doc-chip"
              title={`${pl.title}${pl.correspondent ? ` · ${pl.correspondent}` : ''}`}
              onClick={(e) => e.stopPropagation()}
            >
              <IconDocument size={12} />
              <span className="mm-node-doc-chip-text">{pl.title}</span>
            </a>
          ))}
        </div>
      )}

      {/* Collapse badge (+4) at outgoing edge (DESIGN.md §4.6) */}
      {node.collapsed && hiddenCount > 0 && (
        <button
          type="button"
          className={`mm-collapse-badge ${colorClass}${isLeft ? ' mm-collapse-badge--left' : ' mm-collapse-badge--right'}`}
          aria-label={`${hiddenCount} ausgeblendete Knoten ausklappen`}
          onPointerDown={(e) => e.stopPropagation()}
          onClick={(e) => {
            e.stopPropagation();
            onToggleCollapse(node.id);
          }}
        >
          <span className="mm-collapse-stub" aria-hidden="true" />
          <span className="mm-collapse-pill">+{hiddenCount}</span>
        </button>
      )}
    </div>
  );
});

/** The view in which the map was left on this device, if its place is still there. */
function leftView(doc: MindmapDocument, visibleIds: string[], viewport: DOMRect) {
  const view = loadMapView(doc.id);
  const camera = view?.camera ? cameraAt(view.camera, doc, visibleIds, viewport) : null;
  return camera && { camera, selectedId: view!.selectedId };
}

const areaInside = (insets: CanvasInsets, { width, height }: DOMRect): ScreenArea => ({
  left: insets.left,
  top: insets.top,
  right: width - insets.right,
  bottom: height - insets.bottom,
});

/* ================= Main Canvas Component ================= */
export const MindmapCanvas = forwardRef<MindmapCanvasHandle, MindmapCanvasProps>(
  function MindmapCanvas(
    {
      doc,
      selectedNodeId,
      editingNodeId,
      editingInitialText,
      selectedLinkId,
      connectFromId,
      openFocusNodeId,
      searchMatchIds,
      activeSearchMatchId,
      isMobile,
      sidebarOpen,
      inspectorOpen,
      onSelectNode,
      onStartEditing,
      onCommitEdit,
      onSaveDraft,
      onAddChild,
      onEditDraftChange,
      onToggleChecked,
      onToggleCollapse,
      onMoveNode,
      onCompleteConnect,
      onSelectLink,
      uploads,
      onOpenAttachment,
      onOpenNote,
      onNodeContextMenu,
      onMeasuredSizes,
      onZoomChange,
      onInteractingChange,
      getDockHeight,
      editorStackRef,
      onCameraChange,
    },
    ref,
  ) {
    const containerRef = useRef<HTMLDivElement | null>(null);
    const worldRef = useRef<HTMLDivElement | null>(null);
    const dotBgRef = useRef<HTMLDivElement | null>(null);

    const [camera, setCamera] = useState<CameraState>({ tx: 0, ty: 0, zoom: 1 });
    const cameraRef = useRef<CameraState>(camera);

    const [animateCamera, setAnimateCamera] = useState(false);
    const [dragState, setDragState] = useState<DragState | null>(null);
    const [connectCursor, setConnectCursor] = useState<{ x: number; y: number } | null>(null);
    const [spaceHeld, setSpaceHeld] = useState(false);

    const [measuredMapId, setMeasuredMapId] = useState<string | null>(null);
    const [settledMapId, setSettledMapId] = useState<string | null>(null);
    const userInteractedForMapRef = useRef<boolean>(false);
    const nodeElementsRef = useRef<Map<string, HTMLDivElement>>(new Map());
    const pendingSizeUpdatesRef = useRef<Map<string, Size>>(new Map());
    const sizeRafRef = useRef<number | null>(null);
    const interactEndTimerRef = useRef<number | null>(null);
    /** Set while a node is edited, see below. */
    const editCameraRef = useRef<{ before: CameraState; own: CameraState } | null>(null);
    const editorActionsRef = useRef<{
      insertSnippet: (snippet: FormulaSnippet) => void;
    } | null>(null);
    const docRef = useRef<MindmapDocument>(doc);
    docRef.current = doc;

    const registerEditorActions = useCallback(
      (actions: { insertSnippet: (snippet: FormulaSnippet) => void } | null) => {
        editorActionsRef.current = actions;
      },
      [],
    );

    // Visible nodes & derived O(N) maps
    const visibleIds = useMemo(() => getVisibleNodeIds(doc), [doc]);
    const visibleSet = useMemo(() => new Set(visibleIds), [visibleIds]);
    const effectiveColors = useMemo(() => computeEffectiveColors(doc), [doc]);
    const nodeDepths = useMemo(() => computeNodeDepths(doc), [doc]);
    const taskProgressMap = useMemo(() => getAllTaskProgress(doc), [doc]);

    // Apply visual transform cleanly
    const commitCamera = useCallback(
      (next: CameraState, animate = false) => {
        userInteractedForMapRef.current = true;
        cameraRef.current = next;
        setAnimateCamera(animate);
        setCamera(next);
        onZoomChange(next.zoom);
        onCameraChange?.(next);
      },
      [onCameraChange, onZoomChange],
    );

    const markInteracting = useCallback(
      (active: boolean) => {
        if (interactEndTimerRef.current !== null) {
          window.clearTimeout(interactEndTimerRef.current);
          interactEndTimerRef.current = null;
        }
        if (active) {
          onInteractingChange?.(true);
        } else {
          interactEndTimerRef.current = window.setTimeout(() => {
            interactEndTimerRef.current = null;
            onInteractingChange?.(false);
          }, 200);
        }
      },
      [onInteractingChange],
    );

    const searchingRef = useRef(false);
    searchingRef.current = activeSearchMatchId !== null;

    // Compute visible safe insets accounting for sidebar, inspector, topbar & actionbar
    const getCanvasInsets = useCallback((withKeyboard = true) => {
      if (isMobile) {
        const safe = safeArea();
        const keyboard = withKeyboard && isKeyboardOpen() ? window.innerHeight - visibleBottom() : 0;
        return {
          left: safe.left + 20,
          right: safe.right + 20,
          // Topbar, and the search field below it
          top: safe.top + (searchingRef.current ? 118 : 76),
          bottom: Math.max(safe.bottom + 96, keyboard + 20),
        };
      }
      return {
        left: sidebarOpen ? 240 + 24 + 48 : 48,
        right: inspectorOpen ? 316 + 48 : 48,
        top: 84,
        bottom: 12 + getDockHeight() + 24,
      };
    }, [getDockHeight, inspectorOpen, isMobile, sidebarOpen]);

    const fitView = useCallback(
      (animate = true, mode: 'fit-all' | 'initial' = 'fit-all') => {
        const el = containerRef.current;
        if (!el) return;
        const rect = el.getBoundingClientRect();
        if (rect.width === 0 || rect.height === 0) return;

        const isInitial = mode === 'initial';
        const visibleIds = getVisibleNodeIds(docRef.current);
        // A map can be opened from a search field, then the keyboard is about to close
        const insets = getCanvasInsets(!isInitial);
        const left =
          isInitial && openFocusNodeId === null ? leftView(docRef.current, visibleIds, rect) : null;
        if (left) {
          const selected = selectedNodeId ? docRef.current.nodes[selectedNodeId] : undefined;
          // Selected in the outline meanwhile
          const isNew = selected && selectedNodeId !== left.selectedId;
          commitCamera(isNew ? revealNode(left.camera, selected, areaInside(insets, rect)) : left.camera);
          return;
        }
        commitCamera(
          computeFitCamera({
            doc: docRef.current,
            visibleIds,
            viewport: rect,
            insets,
            readable: isMobile && isInitial,
            mode: isInitial ? 'initial' : 'fit',
            focusNodeId: isInitial ? openFocusNodeId : null,
          }),
          animate,
        );
      },
      [commitCamera, getCanvasInsets, isMobile, openFocusNodeId, selectedNodeId],
    );

    const zoomAroundScreenPoint = useCallback(
      (nextZoomRaw: number, screenX: number, screenY: number, animate = false, minZoom = MIN_ZOOM) => {
        const prev = cameraRef.current;
        const nextZoom = clampZoom(nextZoomRaw, minZoom);
        if (nextZoom === prev.zoom) return;
        const worldX = (screenX - prev.tx) / prev.zoom;
        const worldY = (screenY - prev.ty) / prev.zoom;
        commitCamera(
          {
            zoom: nextZoom,
            tx: screenX - worldX * nextZoom,
            ty: screenY - worldY * nextZoom,
          },
          animate,
        );
      },
      [commitCamera],
    );

    const panToNode = useCallback(
      (
        nodeId: string,
        options?: { minZoom?: number },
      ) => {
        const el = containerRef.current;
        const node = docRef.current.nodes[nodeId];
        if (!el || !node) return;
        const rect = el.getBoundingClientRect();
        const prev = cameraRef.current;
        const nextZoom =
          options?.minZoom !== undefined
            ? clampZoom(Math.max(prev.zoom, options.minZoom), Math.min(MIN_ZOOM, prev.zoom))
            : prev.zoom;

        const insets = getCanvasInsets();
        const availW = Math.max(120, rect.width - insets.left - insets.right);
        const centerX = insets.left + availW / 2;

        let targetTx = prev.tx;
        let targetTy = prev.ty;

        const projectedX = node.position.x * nextZoom + prev.tx;
        const projectedY = node.position.y * nextZoom + prev.ty;
        const halfH = (node.size.height * nextZoom) / 2;

        const margin = 60;
        const outX =
          projectedX < insets.left + margin || projectedX > rect.width - insets.right - margin;
        const outY =
          projectedY - halfH < insets.top + 20 ||
          projectedY + halfH > rect.height - insets.bottom - 20;
        if (outX || nextZoom !== prev.zoom) {
          targetTx = centerX - node.position.x * nextZoom;
        }
        if (outY || nextZoom !== prev.zoom) {
          const availH = Math.max(120, rect.height - insets.top - insets.bottom);
          targetTy = insets.top + availH / 2 - node.position.y * nextZoom;
        }

        commitCamera({ tx: targetTx, ty: targetTy, zoom: nextZoom }, true);
      },
      [commitCamera, getCanvasInsets],
    );

    const getNodeScreenRect = useCallback((nodeId: string, source = docRef.current) => {
      const node = source.nodes[nodeId];
      const el = containerRef.current;
      if (!node || !el) return null;
      const rect = el.getBoundingClientRect();
      const cam = cameraRef.current;
      const hw = (node.size.width * cam.zoom) / 2;
      const hh = (node.size.height * cam.zoom) / 2;
      const cx = rect.left + node.position.x * cam.zoom + cam.tx;
      const cy = rect.top + node.position.y * cam.zoom + cam.ty;
      return {
        left: cx - hw,
        top: cy - hh,
        right: cx + hw,
        bottom: cy + hh,
        centerX: cx,
      };
    }, []);

    useImperativeHandle(
      ref,
      () => ({
        fitView,
        focus: () => {
          containerRef.current?.focus({ preventScroll: true });
        },
        zoomIn: () => {
          const el = containerRef.current;
          if (!el) return;
          const rect = el.getBoundingClientRect();
          const current = cameraRef.current.zoom;
          const next = stepZoomIn(current);
          if (next === current) return;
          zoomAroundScreenPoint(next, rect.width / 2, rect.height / 2, true);
        },
        zoomOut: () => {
          const el = containerRef.current;
          if (!el) return;
          const rect = el.getBoundingClientRect();
          const current = cameraRef.current.zoom;
          const next = stepZoomOut(current);
          if (next === current) return;
          zoomAroundScreenPoint(next, rect.width / 2, rect.height / 2, true);
        },
        setZoom: (nextZoom: number) => {
          const el = containerRef.current;
          if (!el) return;
          const rect = el.getBoundingClientRect();
          zoomAroundScreenPoint(nextZoom, rect.width / 2, rect.height / 2, true);
        },
        panToNode,
        insertFormulaSnippet: (snippet: FormulaSnippet) => {
          editorActionsRef.current?.insertSnippet(snippet);
        },
        getNodeScreenRect,
        getView: () => {
          const el = containerRef.current;
          const shown = docRef.current;
          if (!el || settledMapId !== shown.id) return null;
          return anchorOf(
            // While a node is edited, the camera is only there for that
            editCameraRef.current?.before ?? cameraRef.current,
            shown,
            // A new node may stay empty and disappear
            getVisibleNodeIds(shown).filter((id) => id !== editingNodeId || id === shown.rootId),
            el.getBoundingClientRect(),
          );
        },
      }),
      [editingNodeId, fitView, getNodeScreenRect, panToNode, settledMapId, zoomAroundScreenPoint],
    );

    // Turning the phone keeps the middle of the map in the middle
    useEffect(() => {
      const el = containerRef.current;
      if (!el || !isMobile) return;
      let { width, height } = el.getBoundingClientRect();
      const observer = new ResizeObserver(() => {
        const rect = el.getBoundingClientRect();
        const [dx, dy] = [(rect.width - width) / 2, (rect.height - height) / 2];
        ({ width, height } = rect);
        if (dx === 0 && dy === 0) return;
        const { tx, ty, zoom } = cameraRef.current;
        commitCamera({ tx: tx + dx, ty: ty + dy, zoom });
      });
      observer.observe(el);
      return () => observer.disconnect();
    }, [commitCamera, isMobile]);

    // Opening a map: keep it hidden until fonts are loaded and nodes are measured, then place the camera
    // exactly once. Must depend on doc.id only, a re-render in between would cancel the placement.
    const fitViewRef = useRef(fitView);
    fitViewRef.current = fitView;
    useLayoutEffect(() => {
      fitViewRef.current(false, 'initial');
      userInteractedForMapRef.current = false;
      return waitForNodeFonts({
        maxWaitMs: OPEN_MAX_WAIT_MS,
        onReady: () => {
          const batch: Array<{ id: string; size: Size }> = [];
          nodeElementsRef.current.forEach((el, id) => {
            const size = { width: Math.ceil(el.offsetWidth), height: Math.ceil(el.offsetHeight) };
            if (size.width > 0 && size.height > 0) batch.push({ id, size });
          });
          // Drop queued sizes, they may still stem from the fallback font
          pendingSizeUpdatesRef.current.clear();
          onMeasuredSizes(batch);
          setMeasuredMapId(doc.id);
        },
      });
      // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [doc.id]);

    // Runs in the same commit as the measured layout and before paint, so no wrong position is ever visible
    useLayoutEffect(() => {
      if (measuredMapId !== doc.id) return;
      // Apply node positions while their transitions are still off, otherwise they glide after the reveal
      void containerRef.current?.offsetWidth;
      if (!userInteractedForMapRef.current) fitViewRef.current(false, 'initial');
      setSettledMapId(doc.id);
    }, [doc.id, measuredMapId]);

    // ---------- Camera while a node is edited (DESIGN.md §5.3) ----------
    // One drive when the keyboard is there, small corrections only if the node would be covered, and one
    // drive back. `own` is what was set here last: anything else means that the user moved the map.
    const editWaitRef = useRef<number | null>(null);

    const keepEditedNodeVisible = useCallback((firstDrive: boolean) => {
      const edit = editCameraRef.current;
      const node = editingNodeId ? docRef.current.nodes[editingNodeId] : undefined;
      if (!edit || !node || (!isMobile && !isKeyboardOpen())) return;
      const insets = getCanvasInsets();
      const { width } = containerRef.current!.getBoundingClientRect();
      const stack = editorStackRef.current;
      const bottom = visibleBottom() - (stack ? stack.offsetHeight + EDITOR_STACK_GAP : 0) - 16;
      const el = nodeElementsRef.current.get(node.id);
      const field = el?.querySelector('textarea');
      // Nodes grow away from the center while typing. With room for that the map stays still
      const box = { position: { ...node.position }, size: { ...node.size } };
      const maxWidth = firstDrive && el ? parseFloat(getComputedStyle(el).maxWidth) : NaN;
      if (maxWidth > box.size.width) {
        const growth = maxWidth - box.size.width;
        const direction = node.parentId === null ? 0 : node.side === 'left' ? -1 : 1;
        box.position.x += (direction * growth) / 2;
        box.size.width = maxWidth;
      }
      const area = {
        left: insets.left,
        right: width - insets.right,
        // Held sideways there is only room without the topbar, see app.css
        top: isMobile && isLowScreen() ? safeArea().top + 8 : insets.top,
        bottom,
      };
      const options = {
        minZoom: isMobile ? 1 : 0,
        showEnd: field?.selectionEnd === field?.value.length,
      };
      // While typing it waits until the node comes close to the edge, not for every pixel
      const loose = { left: area.left - 10, top: area.top - 10, right: area.right + 10, bottom: bottom + 10 };
      if (!firstDrive && revealNode(cameraRef.current, box, loose, options) === cameraRef.current) return;
      const next = revealNode(cameraRef.current, box, area, options);
      if (next === cameraRef.current) return;
      if (edit.own === cameraRef.current) edit.own = next;
      commitCamera(next, true);
    }, [commitCamera, editingNodeId, editorStackRef, getCanvasInsets, isMobile]);
    const keepEditedNodeVisibleRef = useRef(keepEditedNodeVisible);
    keepEditedNodeVisibleRef.current = keepEditedNodeVisible;

    const driveSoon = useCallback((ms: number) => {
      if (editWaitRef.current !== null) window.clearTimeout(editWaitRef.current);
      editWaitRef.current = window.setTimeout(() => {
        editWaitRef.current = null;
        keepEditedNodeVisibleRef.current(true);
      }, ms);
    }, []);

    useEffect(() => {
      if (!editingNodeId) return;
      editCameraRef.current ??= { before: cameraRef.current, own: cameraRef.current };
      // The first drive waits for the keyboard, otherwise there would be a second one right after it.
      // With an open keyboard it only waits until the new node is measured.
      driveSoon(isKeyboardOpen() ? 50 : KEYBOARD_WAIT_MS);
      const stopWatching = watchVisibleArea(() => driveSoon(40));
      const observer = new ResizeObserver(() => {
        if (editWaitRef.current === null) keepEditedNodeVisibleRef.current(false);
      });
      if (editorStackRef.current) observer.observe(editorStackRef.current);
      return () => {
        stopWatching();
        observer.disconnect();
        if (editWaitRef.current !== null) window.clearTimeout(editWaitRef.current);
        editWaitRef.current = null;
      };
    }, [driveSoon, editingNodeId, editorStackRef]);

    // The node grows while typing, and may move with it
    const editingNode = editingNodeId ? doc.nodes[editingNodeId] : undefined;
    useEffect(() => {
      if (editingNodeId && editWaitRef.current === null) keepEditedNodeVisibleRef.current(false);
    }, [
      editingNodeId,
      editingNode?.size.width,
      editingNode?.size.height,
      editingNode?.position.x,
      editingNode?.position.y,
    ]);

    // Afterwards back to what was visible before, unless the edited node would be outside of it
    const lastEditedIdRef = useRef<string | null>(null);
    useEffect(() => {
      if (editingNodeId) {
        lastEditedIdRef.current = editingNodeId;
        return;
      }
      const edit = editCameraRef.current;
      editCameraRef.current = null;
      if (!edit || edit.own !== cameraRef.current || (!isMobile && edit.own === edit.before)) return;
      const node = docRef.current.nodes[lastEditedIdRef.current ?? ''];
      const area = areaInside(getCanvasInsets(), containerRef.current!.getBoundingClientRect());
      const back = node ? revealNode(edit.before, node, area) : edit.before;
      if (back !== cameraRef.current) commitCamera(back, true);
    }, [commitCamera, editingNodeId, getCanvasInsets, isMobile]);

    // Spacebar hold for pan mode on desktop
    useEffect(() => {
      const onKeyDown = (e: KeyboardEvent) => {
        if (e.code === 'Space' && !editingNodeId) {
          const tag = (e.target as HTMLElement | null)?.tagName;
          if (tag !== 'INPUT' && tag !== 'TEXTAREA') {
            setSpaceHeld(true);
          }
        }
      };
      const onKeyUp = (e: KeyboardEvent) => {
        if (e.code === 'Space') setSpaceHeld(false);
      };
      const onBlur = () => setSpaceHeld(false);
      window.addEventListener('keydown', onKeyDown);
      window.addEventListener('keyup', onKeyUp);
      window.addEventListener('blur', onBlur);
      return () => {
        window.removeEventListener('keydown', onKeyDown);
        window.removeEventListener('keyup', onKeyUp);
        window.removeEventListener('blur', onBlur);
      };
    }, [editingNodeId]);

    // Shared ResizeObserver for all node DOM elements (throttled via RAF, no flicker)
    const resizeObserverRef = useRef<ResizeObserver | null>(null);
    useEffect(() => {
      if (typeof ResizeObserver === 'undefined') return;
      const observer = new ResizeObserver((entries) => {
        for (const entry of entries) {
          const el = entry.target as HTMLElement;
          const id = el.getAttribute('data-node-id');
          if (!id) continue;
          const w = Math.ceil(el.offsetWidth);
          const h = Math.ceil(el.offsetHeight);
          if (w > 0 && h > 0) {
            pendingSizeUpdatesRef.current.set(id, { width: w, height: h });
          }
        }
        if (sizeRafRef.current === null && pendingSizeUpdatesRef.current.size > 0) {
          sizeRafRef.current = window.requestAnimationFrame(() => {
            sizeRafRef.current = null;
            const batch: Array<{ id: string; size: Size }> = [];
            pendingSizeUpdatesRef.current.forEach((size, id) => {
              batch.push({ id, size });
            });
            pendingSizeUpdatesRef.current.clear();
            if (batch.length > 0) {
              onMeasuredSizes(batch);
            }
          });
        }
      });
      resizeObserverRef.current = observer;

      nodeElementsRef.current.forEach((el) => observer.observe(el));

      // Re-measure all mounted nodes once KaTeX & Inter web fonts finish loading so large formulas never overlap
      let cancelled = false;
      if (typeof document !== 'undefined' && document.fonts && document.fonts.ready) {
        void document.fonts.ready.then(() => {
          if (cancelled) return;
          const batch: Array<{ id: string; size: Size }> = [];
          nodeElementsRef.current.forEach((el, id) => {
            const w = Math.ceil(el.offsetWidth);
            const h = Math.ceil(el.offsetHeight);
            if (w > 0 && h > 0) {
              batch.push({ id, size: { width: w, height: h } });
            }
          });
          if (batch.length > 0) {
            onMeasuredSizes(batch);
          }
        });
      }

      return () => {
        cancelled = true;
        observer.disconnect();
        resizeObserverRef.current = null;
        if (sizeRafRef.current !== null) {
          window.cancelAnimationFrame(sizeRafRef.current);
          sizeRafRef.current = null;
        }
      };
    }, [onMeasuredSizes]);

    const registerNodeElement = useCallback(
      (nodeId: string, el: HTMLDivElement | null) => {
        const prev = nodeElementsRef.current.get(nodeId);
        if (prev && prev !== el) {
          resizeObserverRef.current?.unobserve(prev);
          nodeElementsRef.current.delete(nodeId);
        }
        if (el) {
          nodeElementsRef.current.set(nodeId, el);
          resizeObserverRef.current?.observe(el);
        }
      },
      [],
    );

    const syncNodeSize = useCallback(
      (nodeId: string) => {
        const el = nodeElementsRef.current.get(nodeId);
        const size = docRef.current.nodes[nodeId]?.size;
        if (!el || !size) return;
        const width = Math.ceil(el.offsetWidth);
        const height = Math.ceil(el.offsetHeight);
        if (width === 0 || height === 0) return;
        if (Math.abs(width - size.width) >= 2 || Math.abs(height - size.height) >= 2) {
          onMeasuredSizes([{ id: nodeId, size: { width, height } }]);
        }
      },
      [onMeasuredSizes],
    );

    // Wheel zoom (Ctrl/Meta + wheel or trackpad pinch) & trackpad pan
    useEffect(() => {
      const el = containerRef.current;
      if (!el) return;

      const onWheel = (e: WheelEvent) => {
        e.preventDefault();
        userInteractedForMapRef.current = true;
        markInteracting(true);
        const rect = el.getBoundingClientRect();
        const sx = e.clientX - rect.left;
        const sy = e.clientY - rect.top;
        const delta = wheelPixels(e, rect.height);

        if (e.ctrlKey || e.metaKey) {
          const prevZoom = cameraRef.current.zoom;
          const target = clampManualZoom(prevZoom, prevZoom * wheelZoomFactor(delta.y));
          if (target !== prevZoom) {
            zoomAroundScreenPoint(target, sx, sy, false, Math.min(MIN_ZOOM, prevZoom));
          }
        } else {
          const prev = cameraRef.current;
          commitCamera(
            {
              zoom: prev.zoom,
              tx: prev.tx - delta.x,
              ty: prev.ty - delta.y,
            },
            false,
          );
        }
        markInteracting(false);
      };

      el.addEventListener('wheel', onWheel, { passive: false });
      return () => el.removeEventListener('wheel', onWheel);
    }, [commitCamera, markInteracting, zoomAroundScreenPoint]);

    // Unified Pointer / Touch Gesture State
    const pointersRef = useRef<Map<number, { x: number; y: number }>>(new Map());
    const panAnchorRef = useRef<{
      pointerId: number;
      startX: number;
      startY: number;
      origTx: number;
      origTy: number;
      moved: boolean;
    } | null>(null);
    const pinchRef = useRef<{
      dist: number;
      midX: number;
      midY: number;
      origZoom: number;
      origTx: number;
      origTy: number;
    } | null>(null);
    const lastCanvasTapRef = useRef<{ time: number; x: number; y: number } | null>(null);
    const lastNodeTapRef = useRef<{ nodeId: string; time: number; x: number; y: number } | null>(null);

    const nodeDragRef = useRef<{
      pointerId: number;
      nodeId: string;
      pointerType: string;
      startX: number;
      startY: number;
      active: boolean;
      longPressTimer: number | null;
      latestState: DragState | null;
    } | null>(null);

    const screenToWorld = useCallback((clientX: number, clientY: number) => {
      const el = containerRef.current;
      if (!el) return { x: 0, y: 0 };
      const rect = el.getBoundingClientRect();
      const cam = cameraRef.current;
      return {
        x: (clientX - rect.left - cam.tx) / cam.zoom,
        y: (clientY - rect.top - cam.ty) / cam.zoom,
      };
    }, []);

    const computeDropHit = useCallback(
      (draggedId: string, worldX: number, worldY: number): DragState => {
        const currentDoc = docRef.current;
        const vis = getVisibleNodeIds(currentDoc);
        let dropTargetId: string | null = null;
        let targetSide: 'left' | 'right' | undefined;

        for (const id of vis) {
          if (id === draggedId) continue;
          if (isDescendant(currentDoc, draggedId, id)) continue;
          const n = currentDoc.nodes[id];
          if (!n) continue;
          const pad = 14;
          const left = n.position.x - n.size.width / 2 - pad;
          const right = n.position.x + n.size.width / 2 + pad;
          const top = n.position.y - n.size.height / 2 - pad;
          const bottom = n.position.y + n.size.height / 2 + pad;
          if (worldX >= left && worldX <= right && worldY >= top && worldY <= bottom) {
            dropTargetId = id;
            if (id === currentDoc.rootId) {
              targetSide = worldX < n.position.x ? 'left' : 'right';
            }
            break;
          }
        }

        // Check sibling reorder insertion gap when not directly over another node
        let insertParentId: string | null = null;
        let insertIndex: number | null = null;
        let insertLine: { x: number; y: number; width: number } | null = null;

        if (!dropTargetId) {
          const dragged = currentDoc.nodes[draggedId];
          const parent = dragged?.parentId ? currentDoc.nodes[dragged.parentId] : null;
          if (dragged && parent && parent.childIds.length > 1) {
            const sameSideSiblings = parent.childIds.filter((cid) => {
              const sib = currentDoc.nodes[cid];
              if (!sib) return false;
              if (parent.id === currentDoc.rootId) {
                return sib.side === dragged.side;
              }
              return true;
            });

            if (sameSideSiblings.length > 0) {
              const firstSib = currentDoc.nodes[sameSideSiblings[0]!]!;
              if (Math.abs(worldX - firstSib.position.x) < firstSib.size.width * 0.9) {
                let bestIdx = 0;
                let bestDist = Infinity;
                let bestY = firstSib.position.y - firstSib.size.height / 2 - 10;
                let widest = firstSib.size.width;

                for (let i = 0; i < sameSideSiblings.length; i++) {
                  const sib = currentDoc.nodes[sameSideSiblings[i]!]!;
                  if (sib.size.width > widest) widest = sib.size.width;
                  const topEdge = sib.position.y - sib.size.height / 2 - 8;
                  const dTop = Math.abs(worldY - topEdge);
                  if (dTop < bestDist) {
                    bestDist = dTop;
                    bestIdx = parent.childIds.indexOf(sib.id);
                    bestY = topEdge;
                  }
                  const botEdge = sib.position.y + sib.size.height / 2 + 8;
                  const dBot = Math.abs(worldY - botEdge);
                  if (dBot < bestDist) {
                    bestDist = dBot;
                    bestIdx = parent.childIds.indexOf(sib.id) + 1;
                    bestY = botEdge;
                  }
                }

                if (bestDist < 36) {
                  insertParentId = parent.id;
                  insertIndex = bestIdx;
                  insertLine = {
                    x: firstSib.position.x,
                    y: bestY,
                    width: widest + 8,
                  };
                }
              }
            }
          }
        }

        return {
          nodeId: draggedId,
          ghostX: worldX,
          ghostY: worldY,
          dropTargetId,
          insertParentId,
          insertIndex,
          insertLine,
          targetSide,
        };
      },
      [],
    );

    const clearNodeDrag = useCallback(() => {
      const nd = nodeDragRef.current;
      if (nd?.longPressTimer !== null && nd?.longPressTimer !== undefined) {
        window.clearTimeout(nd.longPressTimer);
      }
      nodeDragRef.current = null;
      setDragState(null);
    }, []);

    const handlePointerDownCanvas = (e: React.PointerEvent<HTMLDivElement>) => {
      if (e.button === 2) return;
      const el = containerRef.current;
      if (!el) return;

      pointersRef.current.set(e.pointerId, { x: e.clientX, y: e.clientY });

      if (pointersRef.current.size === 2) {
        // Begin 2-finger pinch-to-zoom! Cancel any single-finger pan or node drag.
        userInteractedForMapRef.current = true;
        clearNodeDrag();
        panAnchorRef.current = null;
        const pts = Array.from(pointersRef.current.values());
        const p1 = pts[0]!;
        const p2 = pts[1]!;
        const rect = el.getBoundingClientRect();
        pinchRef.current = {
          dist: Math.max(10, Math.hypot(p2.x - p1.x, p2.y - p1.y)),
          midX: (p1.x + p2.x) / 2 - rect.left,
          midY: (p1.y + p2.y) / 2 - rect.top,
          origZoom: cameraRef.current.zoom,
          origTx: cameraRef.current.tx,
          origTy: cameraRef.current.ty,
        };
        markInteracting(true);
        return;
      }

      if (pointersRef.current.size === 1) {
        try {
          el.setPointerCapture(e.pointerId);
        } catch {
          /* ignore */
        }
        panAnchorRef.current = {
          pointerId: e.pointerId,
          startX: e.clientX,
          startY: e.clientY,
          origTx: cameraRef.current.tx,
          origTy: cameraRef.current.ty,
          moved: false,
        };
      }
    };

    const handlePointerDownNode = useCallback(
      (e: React.PointerEvent, nodeId: string) => {
        if (e.button === 2) return;
        if (spaceHeld) return; // Let canvas pan take over when holding Spacebar
        if (editingNodeId === nodeId) {
          e.stopPropagation();
          return;
        }

        // If a second finger touches down on a node, allow pinch-to-zoom on canvas!
        if (pointersRef.current.size >= 1) {
          return;
        }

        e.stopPropagation();

        if (connectFromId) {
          if (connectFromId !== nodeId) {
            onCompleteConnect(nodeId);
          }
          return;
        }

        pointersRef.current.set(e.pointerId, { x: e.clientX, y: e.clientY });
        try {
          containerRef.current?.setPointerCapture(e.pointerId);
        } catch {
          /* ignore */
        }

        const isRoot = nodeId === docRef.current.rootId;
        const entry: NonNullable<typeof nodeDragRef.current> = {
          pointerId: e.pointerId,
          nodeId,
          pointerType: e.pointerType,
          startX: e.clientX,
          startY: e.clientY,
          active: false,
          longPressTimer: null,
          latestState: null,
        };

        if (!isRoot && e.pointerType === 'touch') {
          entry.longPressTimer = window.setTimeout(() => {
            if (!nodeDragRef.current || nodeDragRef.current.pointerId !== e.pointerId) return;
            nodeDragRef.current.active = true;
            const w = screenToWorld(entry.startX, entry.startY);
            const st = computeDropHit(nodeId, w.x, w.y);
            nodeDragRef.current.latestState = st;
            setDragState(st);
            markInteracting(true);
            if (typeof navigator !== 'undefined' && typeof navigator.vibrate === 'function') {
              navigator.vibrate(8);
            }
          }, 380);
        }

        nodeDragRef.current = entry;
      },
      [
        computeDropHit,
        connectFromId,
        editingNodeId,
        markInteracting,
        onCompleteConnect,
        screenToWorld,
        spaceHeld,
      ],
    );

    const handlePointerMoveCanvas = (e: React.PointerEvent<HTMLDivElement>) => {
      if (connectFromId) {
        const w = screenToWorld(e.clientX, e.clientY);
        setConnectCursor(w);
      }

      if (pointersRef.current.has(e.pointerId)) {
        pointersRef.current.set(e.pointerId, { x: e.clientX, y: e.clientY });
      }

      // 2-finger pinch zoom & pan
      if (pinchRef.current && pointersRef.current.size >= 2) {
        const el = containerRef.current;
        if (!el) return;
        const rect = el.getBoundingClientRect();
        const pts = Array.from(pointersRef.current.values());
        const p1 = pts[0]!;
        const p2 = pts[1]!;
        const dist = Math.max(10, Math.hypot(p2.x - p1.x, p2.y - p1.y));
        const midX = (p1.x + p2.x) / 2 - rect.left;
        const midY = (p1.y + p2.y) / 2 - rect.top;
        const pinch = pinchRef.current;

        const nextZoom = clampManualZoom(pinch.origZoom, pinch.origZoom * (dist / pinch.dist));
        const worldMidX = (pinch.midX - pinch.origTx) / pinch.origZoom;
        const worldMidY = (pinch.midY - pinch.origTy) / pinch.origZoom;

        commitCamera(
          {
            zoom: nextZoom,
            tx: midX - worldMidX * nextZoom,
            ty: midY - worldMidY * nextZoom,
          },
          false,
        );
        return;
      }

      // Node dragging / reparenting
      const nd = nodeDragRef.current;
      if (nd && nd.pointerId === e.pointerId) {
        const moveDist = Math.hypot(e.clientX - nd.startX, e.clientY - nd.startY);
        if (!nd.active) {
          if (nd.pointerType === 'touch') {
            // Finger moved before long-press fired -> cancel long-press and switch to canvas pan!
            if (moveDist > 10) {
              clearNodeDrag();
              panAnchorRef.current = {
                pointerId: e.pointerId,
                startX: e.clientX,
                startY: e.clientY,
                origTx: cameraRef.current.tx,
                origTy: cameraRef.current.ty,
                moved: true,
              };
              markInteracting(true);
            }
            return;
          } else if (nd.nodeId !== docRef.current.rootId && moveDist > 6) {
            nd.active = true;
            markInteracting(true);
          } else {
            return;
          }
        }

        const w = screenToWorld(e.clientX, e.clientY);
        const st = computeDropHit(nd.nodeId, w.x, w.y);
        nd.latestState = st;
        setDragState(st);
        return;
      }

      // 1-finger / mouse canvas pan
      const pan = panAnchorRef.current;
      if (pan && pan.pointerId === e.pointerId) {
        const dx = e.clientX - pan.startX;
        const dy = e.clientY - pan.startY;
        if (!pan.moved && Math.hypot(dx, dy) > 4) {
          pan.moved = true;
          userInteractedForMapRef.current = true;
          markInteracting(true);
        }
        if (pan.moved) {
          commitCamera(
            {
              zoom: cameraRef.current.zoom,
              tx: pan.origTx + dx,
              ty: pan.origTy + dy,
            },
            false,
          );
        }
      }
    };

    const handlePointerUpOrCancel = (e: React.PointerEvent<HTMLDivElement>) => {
      pointersRef.current.delete(e.pointerId);

      if (pinchRef.current && pointersRef.current.size < 2) {
        pinchRef.current = null;
        markInteracting(false);
      }

      // Finish node tap or drag
      const nd = nodeDragRef.current;
      if (nd && nd.pointerId === e.pointerId) {
        if (nd.longPressTimer !== null) {
          window.clearTimeout(nd.longPressTimer);
          nd.longPressTimer = null;
        }
        const wasActive = nd.active;
        const latest = nd.latestState;
        const nodeId = nd.nodeId;
        const pType = nd.pointerType;
        nodeDragRef.current = null;
        setDragState(null);

        if (wasActive && latest) {
          markInteracting(false);
          if (latest.dropTargetId) {
            onMoveNode(nodeId, latest.dropTargetId, undefined, latest.targetSide);
            onSelectNode(nodeId);
          } else if (latest.insertParentId !== null && latest.insertIndex !== null) {
            onMoveNode(nodeId, latest.insertParentId, latest.insertIndex);
            onSelectNode(nodeId);
          }
        } else {
          // Regular tap / click on node. The pointer capture sends the browser's dblclick to the canvas,
          // so double clicks are detected here as well (500 ms is the usual system default for a mouse).
          const now = Date.now();
          const prevTap = lastNodeTapRef.current;
          if (
            prevTap &&
            prevTap.nodeId === nodeId &&
            now - prevTap.time < (pType === 'touch' ? 340 : 500) &&
            Math.hypot(e.clientX - prevTap.x, e.clientY - prevTap.y) < 28
          ) {
            lastNodeTapRef.current = null;
            onSelectNode(nodeId);
            onStartEditing(nodeId);
          } else {
            lastNodeTapRef.current = { nodeId, time: now, x: e.clientX, y: e.clientY };
            onSelectNode(nodeId);
          }
        }
        return;
      }

      // Finish canvas pan / tap
      const pan = panAnchorRef.current;
      if (pan && pan.pointerId === e.pointerId) {
        const moved = pan.moved;
        panAnchorRef.current = null;
        if (moved) {
          markInteracting(false);
        } else {
          // Empty canvas tap -> deselect; double-tap -> zoom 100% at tap point (DESIGN.md §5.2)
          const now = Date.now();
          const prev = lastCanvasTapRef.current;
          if (
            prev &&
            now - prev.time < 340 &&
            Math.hypot(e.clientX - prev.x, e.clientY - prev.y) < 28
          ) {
            lastCanvasTapRef.current = null;
            const el = containerRef.current;
            if (el) {
              const rect = el.getBoundingClientRect();
              zoomAroundScreenPoint(
                1.0,
                e.clientX - rect.left,
                e.clientY - rect.top,
                true,
              );
            }
          } else {
            lastCanvasTapRef.current = { time: now, x: e.clientX, y: e.clientY };
            if (editingNodeId) {
              // Clicking outside commits editing naturally via blur
            }
            onSelectNode(null);
          }
        }
      }
    };

    const handleContextMenuNode = useCallback(
      (e: React.MouseEvent, nodeId: string) => {
        e.preventDefault();
        e.stopPropagation();
        onSelectNode(nodeId);
        onNodeContextMenu(nodeId, e.clientX, e.clientY);
      },
      [onNodeContextMenu, onSelectNode],
    );

    // Clear connect preview when leaving connect mode
    useEffect(() => {
      if (!connectFromId) setConnectCursor(null);
    }, [connectFromId]);

    // Edges list (parent -> child cubic Bezier per DESIGN.md §4.3)
    const edges = useMemo(() => {
      const result: Array<{
        id: string;
        d: string;
        strokeWidth: number;
        colorClass: string;
        done: boolean;
      }> = [];

      for (const id of visibleIds) {
        const node = doc.nodes[id];
        if (!node || !node.parentId || !visibleSet.has(node.parentId)) continue;
        const parent = doc.nodes[node.parentId];
        if (!parent) continue;

        const depth = nodeDepths.get(id) ?? 1;
        const isLeft = node.side === 'left' || node.position.x < parent.position.x;
        const p0x =
          parent.position.x + (isLeft ? -parent.size.width / 2 : parent.size.width / 2);
        const p0y = parent.position.y;
        const p3x =
          node.position.x + (isLeft ? node.size.width / 2 : -node.size.width / 2);
        const p3y = node.position.y;
        const dx = p3x - p0x;
        const p1x = p0x + 0.5 * dx;
        const p2x = p3x - 0.5 * dx;

        const strokeWidth = depth === 1 ? 3 : depth === 2 ? 2 : 1.5;
        const effColor = effectiveColors.get(id) ?? null;
        const progress = taskProgressMap.get(id) ?? { done: 0, total: 0 };
        const nodeDone =
          (node.task !== null && node.task.checked && (progress.total === 0 || progress.done === progress.total)) ||
          (node.task === null && progress.total > 0 && progress.done === progress.total);

        result.push({
          id: `${parent.id}__${node.id}`,
          d: `M ${p0x} ${p0y} C ${p1x} ${p0y} ${p2x} ${p3y} ${p3x} ${p3y}`,
          strokeWidth,
          colorClass: getBranchColorClass(effColor),
          done: nodeDone,
        });
      }
      return result;
    }, [doc.nodes, effectiveColors, nodeDepths, taskProgressMap, visibleIds, visibleSet]);

    // Visible cross-links
    const visibleCrossLinks = useMemo(() => {
      const rootNode = doc.nodes[doc.rootId] ?? null;
      return doc.crossLinks
        .filter((l) => visibleSet.has(l.fromId) && visibleSet.has(l.toId))
        .map((link) => {
          const from = doc.nodes[link.fromId]!;
          const to = doc.nodes[link.toId]!;
          return {
            link,
            geom: getCrossLinkGeometry(from, to, rootNode),
          };
        });
    }, [doc.crossLinks, doc.nodes, doc.rootId, visibleSet]);

    // Dot grid opacity (fades from 0.5 -> 0.35 to 0, DESIGN.md §4.1)
    const dotOpacity =
      camera.zoom >= 0.5
        ? 1
        : camera.zoom <= 0.35
          ? 0
          : (camera.zoom - 0.35) / 0.15;
    const gridSpacing = 24 * camera.zoom;
    const majorSpacing = 120 * camera.zoom;
    const showMajorDots = camera.zoom >= 0.75;

    const nonScaling = camera.zoom < 0.5;
    const connectSourceNode = connectFromId ? doc.nodes[connectFromId] ?? null : null;
    const draggedNode = dragState ? doc.nodes[dragState.nodeId] ?? null : null;

    return (
      <div
        ref={containerRef}
        className={`mm-canvas${settledMapId !== doc.id ? ' is-settling' : ''}${spaceHeld ? ' is-pan-cursor' : ''}${connectFromId ? ' is-connect-mode' : ''}`}
        role="tree"
        tabIndex={0}
        aria-label={doc.title}
        aria-activedescendant={
          selectedNodeId && visibleIds.includes(selectedNodeId)
            ? `mm-node-${selectedNodeId}`
            : undefined
        }
        onPointerDownCapture={(e) => {
          userInteractedForMapRef.current = true;
          if (!editingNodeId && !(e.target instanceof Element && e.target.closest('input, textarea'))) {
            containerRef.current?.focus({ preventScroll: true });
          }
        }}
        onPointerDown={handlePointerDownCanvas}
        onPointerMove={handlePointerMoveCanvas}
        onPointerUp={handlePointerUpOrCancel}
        onPointerCancel={handlePointerUpOrCancel}
        onContextMenu={(e) => e.preventDefault()}
        onScroll={(e) => {
          // Browsers scroll even this to show a focused node. The camera takes over, nothing moves
          const el = e.currentTarget;
          const { scrollLeft, scrollTop } = el;
          if (e.target !== el || (scrollLeft === 0 && scrollTop === 0)) return;
          el.scrollTo(0, 0);
          const { tx, ty, zoom } = cameraRef.current;
          commitCamera({ tx: tx - scrollLeft, ty: ty - scrollTop, zoom });
        }}
      >
        {/* 24px calm dot grid layer (DESIGN.md §4.1) */}
        <div
          ref={dotBgRef}
          className="mm-canvas-dots"
          aria-hidden="true"
          style={{
            opacity: dotOpacity,
            backgroundImage: showMajorDots
              ? 'radial-gradient(circle, var(--mm-canvas-dot-major) 1.3px, transparent 1.3px), radial-gradient(circle, var(--mm-canvas-dot) 1.2px, transparent 1.2px)'
              : 'radial-gradient(circle, var(--mm-canvas-dot) 1.2px, transparent 1.2px)',
            backgroundSize: showMajorDots
              ? `${majorSpacing}px ${majorSpacing}px, ${gridSpacing}px ${gridSpacing}px`
              : `${gridSpacing}px ${gridSpacing}px`,
            backgroundPosition: showMajorDots
              ? `${camera.tx}px ${camera.ty}px, ${camera.tx}px ${camera.ty}px`
              : `${camera.tx}px ${camera.ty}px`,
          }}
        />

        {/* GPU-accelerated World Layer */}
        <div
          ref={worldRef}
          className={`mm-world${animateCamera ? ' is-animated' : ''}`}
          style={{
            transform: `translate3d(${camera.tx}px, ${camera.ty}px, 0) scale(${camera.zoom})`,
          }}
        >
          {/* SVG Edges & Cross-links Layer */}
          <svg className="mm-svg-layer" aria-hidden="true">
            {/* Branch edges */}
            {edges.map((edge) => (
              <path
                key={edge.id}
                d={edge.d}
                className={`mm-edge ${edge.colorClass}${edge.done ? ' is-done' : ''}`}
                strokeWidth={edge.strokeWidth}
                vectorEffect={nonScaling ? 'non-scaling-stroke' : undefined}
              />
            ))}

            {/* Cross-links */}
            {visibleCrossLinks.map(({ link, geom }) => {
              const isLinkSelected = selectedLinkId === link.id;
              return (
                <g key={link.id} className={`mm-crosslink-group${isLinkSelected ? ' is-selected' : ''}`}>
                  <path
                    d={geom.d}
                    className="mm-crosslink-hit"
                    onPointerDown={(e) => e.stopPropagation()}
                    onClick={(e) => {
                      e.stopPropagation();
                      onSelectLink(link);
                    }}
                  />
                  <path
                    d={geom.d}
                    className="mm-crosslink-path"
                    strokeWidth={isLinkSelected ? 2.5 : 1.5}
                    vectorEffect={nonScaling ? 'non-scaling-stroke' : undefined}
                  />
                  <polyline
                    points={geom.arrowPoints}
                    className="mm-crosslink-arrow"
                  />
                  {isLinkSelected && (
                    <>
                      <circle cx={geom.p0x} cy={geom.p0y} r="6" className="mm-crosslink-handle" />
                      <circle cx={geom.p3x} cy={geom.p3y} r="6" className="mm-crosslink-handle" />
                    </>
                  )}
                </g>
              );
            })}

            {/* Connect-mode preview line */}
            {connectSourceNode && connectCursor && (
              <line
                x1={connectSourceNode.position.x}
                y1={connectSourceNode.position.y}
                x2={connectCursor.x}
                y2={connectCursor.y}
                className="mm-crosslink-preview"
              />
            )}
          </svg>

          {/* Cross-link label pills (HTML so crisp text & opaque pill interrupts line) */}
          {visibleCrossLinks.map(({ link, geom }) =>
            link.label ? (
              <button
                key={`label-${link.id}`}
                type="button"
                className={`mm-crosslink-label${selectedLinkId === link.id ? ' is-selected' : ''}`}
                style={{
                  transform: `translate3d(${geom.midX}px, ${geom.midY}px, 0) translate(-50%, -50%)`,
                }}
                onPointerDown={(e) => e.stopPropagation()}
                onClick={(e) => {
                  e.stopPropagation();
                  onSelectLink(link);
                }}
              >
                {link.label}
              </button>
            ) : null,
          )}

          {/* Sibling reorder insert line */}
          {dragState?.insertLine && (
            <div
              className="mm-drop-insert-line"
              style={{
                width: `${dragState.insertLine.width}px`,
                transform: `translate3d(${dragState.insertLine.x}px, ${dragState.insertLine.y}px, 0) translate(-50%, -50%)`,
              }}
              aria-hidden="true"
            />
          )}

          {/* Nodes */}
          {visibleIds.map((id) => {
            const node = doc.nodes[id];
            if (!node) return null;
            const depth = nodeDepths.get(id) ?? 0;
            const effectiveColor = effectiveColors.get(id) ?? null;
            const progress = taskProgressMap.get(id) ?? { done: 0, total: 0 };
            const hiddenCount = node.collapsed
              ? getHiddenDescendantCount(doc, id)
              : 0;
            const ariaLabel = formatNodeAccessibleLabel(doc, id, { progress, hiddenCount });
            const { posInSet, setSize } = getNodeSiblingPosition(doc, id);

            return (
              <NodeCard
                key={id}
                mapId={doc.id}
                node={node}
                uploads={uploads.get(id)}
                depth={depth}
                effectiveColor={effectiveColor}
                progress={progress}
                hiddenCount={hiddenCount}
                ariaLabel={ariaLabel}
                posInSet={posInSet}
                setSize={setSize}
                isSelected={selectedNodeId === id}
                isEditing={editingNodeId === id}
                editingInitialText={editingNodeId === id ? editingInitialText : null}
                isDropTarget={dragState?.dropTargetId === id}
                isDragging={dragState?.nodeId === id}
                isSearchMatch={searchMatchIds.has(id)}
                isActiveSearchMatch={activeSearchMatchId === id}
                isMobile={isMobile}
                onPointerDownNode={handlePointerDownNode}
                onContextMenuNode={handleContextMenuNode}
                onToggleChecked={onToggleChecked}
                onToggleCollapse={onToggleCollapse}
                onOpenAttachment={onOpenAttachment}
                onOpenNote={onOpenNote}
                onCommitEdit={onCommitEdit}
                onSaveDraft={onSaveDraft}
                onAddChild={onAddChild}
                onEditDraftChange={onEditDraftChange}
                registerNodeElement={registerNodeElement}
                onSyncSize={syncNodeSize}
                registerEditorActions={registerEditorActions}
              />
            );
          })}

          {/* Reparent Drag Ghost */}
          {dragState && draggedNode && (
            <div
              className={`mm-node mm-node--ghost ${
                (nodeDepths.get(draggedNode.id) ?? 2) === 1
                  ? 'mm-node--branch'
                  : 'mm-node--sub'
              } ${getBranchColorClass(effectiveColors.get(draggedNode.id) ?? null)}`}
              style={{
                transform: `translate3d(${dragState.ghostX}px, ${dragState.ghostY}px, 0) translate(-50%, -50%)`,
              }}
              aria-hidden="true"
            >
              <div className="mm-node-inner">
                <RichNodeText text={draggedNode.text} placeholder="Knoten" />
              </div>
            </div>
          )}
        </div>
      </div>
    );
  },
);
