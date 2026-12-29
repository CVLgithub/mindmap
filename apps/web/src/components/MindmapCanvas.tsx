import React, {
  forwardRef,
  useCallback,
  useEffect,
  useImperativeHandle,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  getAllTaskProgress,
  getHiddenDescendantCount,
  getSubtreeIds,
  getVisibleNodeIds,
  isDescendant,
  type CrossLink,
  type MindmapDocument,
  type MindmapNode,
  type NodeAttachment,
  type NodeColorId,
  type Point,
  type Size,
  type TaskProgress,
} from '@mindmap/core';
import { assetUrl } from '../api/client';
import {
  computeEffectiveColors,
  computeNodeDepths,
  getBranchColorClass,
} from '../utils/format';
import {
  applyFormulaSnippet,
  hasDisplayMath,
  hasMathSegments,
  hasUnescapedDollar,
  type FormulaSnippet,
} from '../utils/math';
import { RichNodeText } from './RichNodeText';
import { IconCheck, IconDocument, IconNote } from './Icons';

export interface CameraState {
  tx: number;
  ty: number;
  zoom: number;
}

export interface MindmapCanvasHandle {
  fitView: (animate?: boolean) => void;
  zoomIn: () => void;
  zoomOut: () => void;
  setZoom: (nextZoom: number) => void;
  panToNode: (nodeId: string, options?: { minZoom?: number; targetBottomY?: number }) => void;
  insertFormulaSnippet: (snippet: FormulaSnippet) => void;
  getNodeScreenRect: (nodeId: string) => {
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
  searchMatchIds: Set<string>;
  activeSearchMatchId: string | null;
  isMobile: boolean;
  sidebarOpen: boolean;
  inspectorOpen: boolean;
  onSelectNode: (nodeId: string | null) => void;
  onStartEditing: (nodeId: string, replaceWithChar?: string) => void;
  onCommitEdit: (nodeId: string, text: string) => void;
  onCancelEdit: () => void;
  onEditDraftChange?: (text: string) => void;
  onToggleChecked: (nodeId: string) => void;
  onToggleCollapse: (nodeId: string) => void;
  onMoveNode: (
    nodeId: string,
    newParentId: string,
    insertIndex?: number,
    side?: 'left' | 'right',
  ) => void;
  onSetNodePosition: (
    nodeId: string,
    position: Point,
    moveSubtree?: boolean,
  ) => void;
  onCompleteConnect: (targetNodeId: string) => void;
  onSelectLink: (link: CrossLink) => void;
  onOpenAttachment: (nodeId: string, attachment: NodeAttachment) => void;
  onNodeContextMenu: (nodeId: string, x: number, y: number) => void;
  onMeasuredSizes: (updates: Array<{ id: string; size: Size }>) => void;
  onZoomChange: (zoom: number) => void;
  onInteractingChange: (interacting: boolean) => void;
  onCameraChange?: (camera: CameraState) => void;
}

const MIN_ZOOM = 0.25;
const MAX_ZOOM = 3.0;
const ZOOM_STEPS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3];

function clampZoom(z: number): number {
  return Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, z));
}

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
  dx: number;
  dy: number;
  targetX: number;
  targetY: number;
  moveSubtree: boolean;
  movingIds: Set<string>;
  dropTargetId: string | null;
  insertParentId: string | null;
  insertIndex: number | null;
  insertLine: { x: number; y: number; width: number } | null;
  targetSide?: 'left' | 'right';
}

/* ================= Memoized Node Card ================= */
interface NodeCardProps {
  mapId: string;
  node: MindmapNode;
  displayX: number;
  displayY: number;
  depth: number;
  effectiveColor: NodeColorId | null;
  progress: TaskProgress;
  hiddenCount: number;
  isSelected: boolean;
  isEditing: boolean;
  editingInitialText: string | null;
  isDropTarget: boolean;
  isDragging: boolean;
  isSubtreeDragging: boolean;
  isReparenting: boolean;
  isSearchMatch: boolean;
  isActiveSearchMatch: boolean;
  isMobile: boolean;
  onPointerDownNode: (e: React.PointerEvent, nodeId: string) => void;
  onContextMenuNode: (e: React.MouseEvent, nodeId: string) => void;
  onDoubleClickNode: (e: React.MouseEvent, nodeId: string) => void;
  onToggleChecked: (nodeId: string) => void;
  onToggleCollapse: (nodeId: string) => void;
  onOpenAttachment: (nodeId: string, attachment: NodeAttachment) => void;
  onCommitEdit: (nodeId: string, text: string) => void;
  onCancelEdit: () => void;
  onEditDraftChange?: (text: string) => void;
  registerNodeElement: (nodeId: string, el: HTMLDivElement | null) => void;
  registerEditorActions: (
    actions: { insertSnippet: (snippet: FormulaSnippet) => void } | null,
  ) => void;
}

const NodeCard = React.memo(function NodeCard({
  mapId,
  node,
  displayX,
  displayY,
  depth,
  effectiveColor,
  progress,
  hiddenCount,
  isSelected,
  isEditing,
  editingInitialText,
  isDropTarget,
  isDragging,
  isSubtreeDragging,
  isReparenting,
  isSearchMatch,
  isActiveSearchMatch,
  isMobile,
  onPointerDownNode,
  onContextMenuNode,
  onDoubleClickNode,
  onToggleChecked,
  onToggleCollapse,
  onOpenAttachment,
  onCommitEdit,
  onCancelEdit,
  onEditDraftChange,
  registerNodeElement,
  registerEditorActions,
}: NodeCardProps): React.ReactElement {
  const [draft, setDraft] = useState(node.text);
  const draftRef = useRef(node.text);
  const textareaRef = useRef<HTMLTextAreaElement | null>(null);
  const committedRef = useRef(false);

  draftRef.current = draft;

  const resizeTextarea = useCallback(() => {
    const ta = textareaRef.current;
    if (!ta) return;
    ta.style.height = 'auto';
    ta.style.height = `${ta.scrollHeight}px`;
  }, []);

  useEffect(() => {
    if (isEditing) {
      committedRef.current = false;
      const startVal =
        editingInitialText !== null ? editingInitialText : node.text;
      setDraft(startVal);
      draftRef.current = startVal;
      onEditDraftChange?.(startVal);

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
          onEditDraftChange?.(nextText);
          window.requestAnimationFrame(() => {
            const input = textareaRef.current;
            if (!input) return;
            input.focus({ preventScroll: true });
            input.setSelectionRange(nextCursor, nextCursor);
            input.style.height = 'auto';
            input.style.height = `${input.scrollHeight}px`;
          });
        },
      });

      const t = window.setTimeout(() => {
        const ta = textareaRef.current;
        if (!ta) return;
        ta.focus({ preventScroll: true });
        if (editingInitialText !== null) {
          ta.setSelectionRange(startVal.length, startVal.length);
        } else {
          ta.select();
        }
        ta.style.height = 'auto';
        ta.style.height = `${ta.scrollHeight}px`;
      }, 15);
      return () => {
        window.clearTimeout(t);
        registerEditorActions(null);
      };
    }
    return undefined;
  }, [
    isEditing,
    editingInitialText,
    node.text,
    onEditDraftChange,
    registerEditorActions,
  ]);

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
    isSubtreeDragging ? 'is-subtree-dragging' : '',
    isReparenting ? 'is-reparenting' : '',
    isDone ? 'is-done' : '',
    isSearchMatch ? 'is-search-match' : '',
    isActiveSearchMatch ? 'is-search-active' : '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <div
      ref={(el) => registerNodeElement(node.id, el)}
      data-node-id={node.id}
      role="treeitem"
      aria-level={depth + 1}
      aria-selected={isSelected}
      aria-expanded={node.childIds.length > 0 ? !node.collapsed : undefined}
      aria-checked={node.task ? node.task.checked : undefined}
      className={classNames}
      style={{
        transform: `translate3d(${displayX}px, ${displayY}px, 0) translate(-50%, -50%)`,
      }}
      onPointerDown={(e) => onPointerDownNode(e, node.id)}
      onDoubleClick={(e) => onDoubleClickNode(e, node.id)}
      onContextMenu={(e) => onContextMenuNode(e, node.id)}
    >
      <div className="mm-node-inner">
        {node.task !== null && (
          <button
            type="button"
            className={`mm-node-checkbox${node.task.checked ? ' is-checked' : ''}`}
            aria-label={
              node.task.checked ? 'Aufgabe als unerledigt markieren' : 'Aufgabe abhaken'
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
                resizeTextarea();
              }}
              onBlur={() => commit(draft)}
              onKeyDown={(e) => {
                e.stopPropagation();
                if (e.key === 'Escape') {
                  e.preventDefault();
                  committedRef.current = true;
                  onCancelEdit();
                } else if (e.key === 'Enter' && !e.shiftKey) {
                  e.preventDefault();
                  commit(draft);
                } else if (e.key === 'Tab') {
                  e.preventDefault();
                  commit(draft);
                }
              }}
            />
          ) : (
            <RichNodeText text={node.text} placeholder="Neuer Knoten" />
          )}
        </div>

        {node.note && node.note.trim().length > 0 && !isEditing && (
          <span className="mm-node-note-icon" title="Notiz vorhanden" aria-label="Notiz vorhanden">
            <IconNote size={13} />
          </span>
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
      {node.attachments.length > 0 && (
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
      searchMatchIds,
      activeSearchMatchId,
      isMobile,
      sidebarOpen,
      inspectorOpen,
      onSelectNode,
      onStartEditing,
      onCommitEdit,
      onCancelEdit,
      onEditDraftChange,
      onToggleChecked,
      onToggleCollapse,
      onMoveNode,
      onSetNodePosition,
      onCompleteConnect,
      onSelectLink,
      onOpenAttachment,
      onNodeContextMenu,
      onMeasuredSizes,
      onZoomChange,
      onInteractingChange,
      onCameraChange,
    },
    ref,
  ) {
    const containerRef = useRef<HTMLDivElement | null>(null);
    const worldRef = useRef<HTMLDivElement | null>(null);
    const dotBgRef = useRef<HTMLDivElement | null>(null);

    const [camera, setCamera] = useState<CameraState>({ tx: 0, ty: 0, zoom: 1 });
    const cameraRef = useRef<CameraState>(camera);
    cameraRef.current = camera;

    const [animateCamera, setAnimateCamera] = useState(false);
    const [dragState, setDragState] = useState<DragState | null>(null);
    const [connectCursor, setConnectCursor] = useState<{ x: number; y: number } | null>(null);
    const [spaceHeld, setSpaceHeld] = useState(false);

    const preEditZoomRef = useRef<number | null>(null);
    const prevMapIdRef = useRef<string | null>(null);
    const userInteractedForMapRef = useRef<boolean>(false);
    const initialRefitDoneRef = useRef<boolean>(false);
    const nodeElementsRef = useRef<Map<string, HTMLDivElement>>(new Map());
    const pendingSizeUpdatesRef = useRef<Map<string, Size>>(new Map());
    const sizeRafRef = useRef<number | null>(null);
    const interactEndTimerRef = useRef<number | null>(null);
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
          onInteractingChange(true);
        } else {
          interactEndTimerRef.current = window.setTimeout(() => {
            interactEndTimerRef.current = null;
            onInteractingChange(false);
          }, 200);
        }
      },
      [onInteractingChange],
    );

    // Compute visible safe insets accounting for sidebar, inspector, topbar & actionbar
    const getCanvasInsets = useCallback(() => {
      if (isMobile) {
        return { left: 20, right: 20, top: 76, bottom: 96 };
      }
      return {
        left: sidebarOpen ? 240 + 24 + 48 : 48,
        right: inspectorOpen ? 316 + 48 : 48,
        top: 84,
        bottom: 48,
      };
    }, [inspectorOpen, isMobile, sidebarOpen]);

    const fitView = useCallback(
      (animate = true, mode: 'fit-all' | 'initial' = 'fit-all') => {
        const el = containerRef.current;
        if (!el) return;
        const rect = el.getBoundingClientRect();
        if (rect.width === 0 || rect.height === 0) return;

        const currentDoc = docRef.current;
        const vis = getVisibleNodeIds(currentDoc);
        let minX = Infinity;
        let minY = Infinity;
        let maxX = -Infinity;
        let maxY = -Infinity;

        for (const id of vis) {
          const n = currentDoc.nodes[id];
          if (!n) continue;
          const hw = n.size.width / 2;
          const hh = n.size.height / 2;
          if (n.position.x - hw < minX) minX = n.position.x - hw;
          if (n.position.y - hh < minY) minY = n.position.y - hh;
          if (n.position.x + hw > maxX) maxX = n.position.x + hw;
          if (n.position.y + hh > maxY) maxY = n.position.y + hh;
        }

        if (!Number.isFinite(minX)) {
          minX = -100;
          maxX = 100;
          minY = -40;
          maxY = 40;
        }

        const insets = getCanvasInsets();
        const availW = Math.max(120, rect.width - insets.left - insets.right);
        const availH = Math.max(120, rect.height - insets.top - insets.bottom);
        const contentW = Math.max(160, maxX - minX);
        const contentH = Math.max(80, maxY - minY);

        const rawZoom = Math.min(availW / contentW, availH / contentH);
        const targetCenterX = insets.left + availW / 2;
        const targetCenterY = insets.top + availH / 2;

        if (isMobile && mode === 'initial') {
          // On iPhone initial open: keep readable zoom (0.72..1.0) centered on root node
          const mobileZoom = Math.max(0.72, Math.min(1.0, rawZoom));
          const rootNode = currentDoc.nodes[currentDoc.rootId];
          const anchorX = rootNode ? rootNode.position.x : 0;
          const anchorY = rootNode ? rootNode.position.y : 0;
          commitCamera(
            {
              zoom: mobileZoom,
              tx: targetCenterX - anchorX * mobileZoom,
              ty: targetCenterY - anchorY * mobileZoom,
            },
            animate,
          );
          return;
        }

        const targetZoom = clampZoom(Math.min(1, rawZoom));
        const contentMidX = (minX + maxX) / 2;
        const contentMidY = (minY + maxY) / 2;

        commitCamera(
          {
            zoom: targetZoom,
            tx: targetCenterX - contentMidX * targetZoom,
            ty: targetCenterY - contentMidY * targetZoom,
          },
          animate,
        );
      },
      [commitCamera, getCanvasInsets, isMobile],
    );

    const zoomAroundScreenPoint = useCallback(
      (nextZoomRaw: number, screenX: number, screenY: number, animate = false) => {
        const prev = cameraRef.current;
        const nextZoom = clampZoom(nextZoomRaw);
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
        options?: { minZoom?: number; targetBottomY?: number },
      ) => {
        const el = containerRef.current;
        const node = docRef.current.nodes[nodeId];
        if (!el || !node) return;
        const rect = el.getBoundingClientRect();
        const prev = cameraRef.current;
        const nextZoom =
          options?.minZoom !== undefined
            ? clampZoom(Math.max(prev.zoom, options.minZoom))
            : prev.zoom;

        const insets = getCanvasInsets();
        const availW = Math.max(120, rect.width - insets.left - insets.right);
        const centerX = insets.left + availW / 2;

        let targetTx = prev.tx;
        let targetTy = prev.ty;

        const projectedX = node.position.x * nextZoom + prev.tx;
        const projectedY = node.position.y * nextZoom + prev.ty;
        const halfH = (node.size.height * nextZoom) / 2;

        if (options?.targetBottomY !== undefined) {
          // Position node cleanly above editor bar & keyboard (DESIGN.md §5.3)
          const topLimit = insets.top + 12;
          const desiredBottom = options.targetBottomY;
          const nodeHeightPx = node.size.height * nextZoom;
          let desiredCenterY = desiredBottom - nodeHeightPx / 2;
          if (desiredCenterY - nodeHeightPx / 2 < topLimit) {
            desiredCenterY = topLimit + nodeHeightPx / 2;
          }
          targetTx = centerX - node.position.x * nextZoom;
          targetTy = desiredCenterY - node.position.y * nextZoom;
        } else {
          const margin = 60;
          const outX =
            projectedX < insets.left + margin ||
            projectedX > rect.width - insets.right - margin;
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
        }

        commitCamera({ tx: targetTx, ty: targetTy, zoom: nextZoom }, true);
      },
      [commitCamera, getCanvasInsets],
    );

    const getNodeScreenRect = useCallback((nodeId: string) => {
      const node = docRef.current.nodes[nodeId];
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
        zoomIn: () => {
          const el = containerRef.current;
          if (!el) return;
          const rect = el.getBoundingClientRect();
          const current = cameraRef.current.zoom;
          const next =
            ZOOM_STEPS.find((s) => s > current + 0.02) ?? MAX_ZOOM;
          zoomAroundScreenPoint(next, rect.width / 2, rect.height / 2, true);
        },
        zoomOut: () => {
          const el = containerRef.current;
          if (!el) return;
          const rect = el.getBoundingClientRect();
          const current = cameraRef.current.zoom;
          let next = MIN_ZOOM;
          for (let i = ZOOM_STEPS.length - 1; i >= 0; i--) {
            if (ZOOM_STEPS[i]! < current - 0.02) {
              next = ZOOM_STEPS[i]!;
              break;
            }
          }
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
      }),
      [fitView, getNodeScreenRect, panToNode, zoomAroundScreenPoint],
    );

    // Fit view once whenever a different map is opened (+ one clean refit after initial DOM measurement)
    useEffect(() => {
      if (prevMapIdRef.current !== doc.id) {
        prevMapIdRef.current = doc.id;
        userInteractedForMapRef.current = false;
        initialRefitDoneRef.current = false;
        const raf = window.requestAnimationFrame(() => {
          fitView(false, 'initial');
        });
        const settleTimer = window.setTimeout(() => {
          if (!userInteractedForMapRef.current && !initialRefitDoneRef.current) {
            initialRefitDoneRef.current = true;
            fitView(false, 'initial');
          }
        }, 120);
        return () => {
          window.cancelAnimationFrame(raf);
          window.clearTimeout(settleTimer);
        };
      }
      return undefined;
    }, [doc.id, fitView]);

    // visualViewport keyboard tracking & auto-pan for editing node (DESIGN.md §5.3)
    useEffect(() => {
      const updateViewportVar = () => {
        const vv = window.visualViewport;
        const bottom = vv ? vv.offsetTop + vv.height : window.innerHeight;
        document.documentElement.style.setProperty('--vv-bottom', `${bottom}px`);
        return bottom;
      };

      const bottomNow = updateViewportVar();

      const adjustForEditing = () => {
        const bottom = updateViewportVar();
        if (!editingNodeId) return;
        const vv = window.visualViewport;
        const kbInset = vv ? Math.max(0, window.innerHeight - bottom) : 0;
        if (isMobile || kbInset > 80) {
          // Account for EditorBar (48px + 8px gap) + stacked FormulaToolbar (44px + 8px gap) + optional preview
          const editingNode = docRef.current.nodes[editingNodeId];
          const extraPreview =
            editingNode && hasUnescapedDollar(editingNode.text) ? 68 : 0;
          const stackedChromeHeight = 48 + 8 + 44 + 8 + extraPreview;
          const targetBottom = bottom - stackedChromeHeight - 16;
          panToNode(editingNodeId, {
            minZoom: 1.0,
            targetBottomY: targetBottom,
          });
        }
      };

      if (editingNodeId) {
        if (cameraRef.current.zoom < 1.0 && isMobile) {
          preEditZoomRef.current = cameraRef.current.zoom;
        }
        const t = window.setTimeout(adjustForEditing, 50);
        const vv = window.visualViewport;
        if (vv) {
          vv.addEventListener('resize', adjustForEditing);
          vv.addEventListener('scroll', adjustForEditing);
        }
        window.addEventListener('resize', adjustForEditing);
        return () => {
          window.clearTimeout(t);
          if (vv) {
            vv.removeEventListener('resize', adjustForEditing);
            vv.removeEventListener('scroll', adjustForEditing);
          }
          window.removeEventListener('resize', adjustForEditing);
        };
      } else if (preEditZoomRef.current !== null) {
        // Restore zoom if it was raised for editing
        const restoreZoom = preEditZoomRef.current;
        preEditZoomRef.current = null;
        const el = containerRef.current;
        if (el) {
          const rect = el.getBoundingClientRect();
          zoomAroundScreenPoint(restoreZoom, rect.width / 2, rect.height / 2, true);
        }
      }

      const vv = window.visualViewport;
      if (vv) {
        vv.addEventListener('resize', updateViewportVar);
        vv.addEventListener('scroll', updateViewportVar);
        return () => {
          vv.removeEventListener('resize', updateViewportVar);
          vv.removeEventListener('scroll', updateViewportVar);
        };
      }
      void bottomNow;
      return undefined;
    }, [editingNodeId, isMobile, panToNode, zoomAroundScreenPoint]);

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

        if (e.ctrlKey || e.metaKey) {
          const factor = Math.exp(-e.deltaY * 0.008);
          zoomAroundScreenPoint(cameraRef.current.zoom * factor, sx, sy, false);
        } else {
          const prev = cameraRef.current;
          commitCamera(
            {
              zoom: prev.zoom,
              tx: prev.tx - e.deltaX,
              ty: prev.ty - e.deltaY,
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
      grabOffsetX: number;
      grabOffsetY: number;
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
      (
        draggedId: string,
        cursorWorldX: number,
        cursorWorldY: number,
        grabOffsetX: number,
        grabOffsetY: number,
        moveSubtree: boolean,
      ): DragState => {
        const currentDoc = docRef.current;
        const dragged = currentDoc.nodes[draggedId];
        const origX = dragged?.position.x ?? cursorWorldX;
        const origY = dragged?.position.y ?? cursorWorldY;
        const targetX = cursorWorldX - grabOffsetX;
        const targetY = cursorWorldY - grabOffsetY;
        const dx = targetX - origX;
        const dy = targetY - origY;
        const movingIds = new Set<string>(
          moveSubtree ? getSubtreeIds(currentDoc, draggedId) : [draggedId],
        );

        let dropTargetId: string | null = null;
        let targetSide: 'left' | 'right' | undefined;
        let insertParentId: string | null = null;
        let insertIndex: number | null = null;
        let insertLine: { x: number; y: number; width: number } | null = null;

        const isRoot = draggedId === currentDoc.rootId;

        if (!isRoot && dragged) {
          const vis = getVisibleNodeIds(currentDoc);
          for (const id of vis) {
            if (id === draggedId) continue;
            if (isDescendant(currentDoc, draggedId, id)) continue;
            // Skip own current parent unless node was manually positioned (dropping on parent re-attaches it)
            if (id === dragged.parentId && !dragged.manualPosition) continue;
            const n = currentDoc.nodes[id];
            if (!n) continue;
            const pad = 4;
            const left = n.position.x - n.size.width / 2 - pad;
            const right = n.position.x + n.size.width / 2 + pad;
            const top = n.position.y - n.size.height / 2 - pad;
            const bottom = n.position.y + n.size.height / 2 + pad;
            if (
              cursorWorldX >= left &&
              cursorWorldX <= right &&
              cursorWorldY >= top &&
              cursorWorldY <= bottom
            ) {
              dropTargetId = id;
              if (id === currentDoc.rootId) {
                targetSide = cursorWorldX < n.position.x ? 'left' : 'right';
              }
              break;
            }
          }

          // Narrow sibling reorder gap only when hovering between/beyond OTHER siblings
          // and only when dropping would genuinely change sibling order (so free positioning isn't hijacked).
          if (!dropTargetId) {
            const parent = dragged.parentId ? currentDoc.nodes[dragged.parentId] : null;
            if (parent && parent.childIds.length > 1) {
              const oldIndex = parent.childIds.indexOf(draggedId);
              const otherSameSide = parent.childIds.filter((cid) => {
                if (cid === draggedId) return false;
                const sib = currentDoc.nodes[cid];
                if (!sib) return false;
                if (parent.id === currentDoc.rootId && currentDoc.layout.direction === 'balanced') {
                  return sib.side === dragged.side;
                }
                return true;
              });

              let bestAdjustedIdx: number | null = null;
              let bestDist = Infinity;
              let bestY = 0;
              let bestX = 0;
              let bestWidth = 0;

              for (const sibId of otherSameSide) {
                const sib = currentDoc.nodes[sibId]!;
                if (Math.abs(cursorWorldX - sib.position.x) > sib.size.width * 0.65) {
                  continue;
                }
                const sibRawIdx = parent.childIds.indexOf(sibId);

                const candidates: Array<{ rawIdx: number; edgeY: number }> = [
                  { rawIdx: sibRawIdx, edgeY: sib.position.y - sib.size.height / 2 - 9 },
                  { rawIdx: sibRawIdx + 1, edgeY: sib.position.y + sib.size.height / 2 + 9 },
                ];

                for (const c of candidates) {
                  const adjusted =
                    oldIndex !== -1 && c.rawIdx > oldIndex ? c.rawIdx - 1 : c.rawIdx;
                  if (adjusted === oldIndex) continue;
                  const dist = Math.abs(cursorWorldY - c.edgeY);
                  if (dist < 10 && dist < bestDist) {
                    bestDist = dist;
                    bestAdjustedIdx = adjusted;
                    bestY = c.edgeY;
                    bestX = sib.position.x;
                    bestWidth = sib.size.width + 10;
                  }
                }
              }

              if (bestAdjustedIdx !== null) {
                insertParentId = parent.id;
                insertIndex = bestAdjustedIdx;
                insertLine = {
                  x: bestX,
                  y: bestY,
                  width: bestWidth,
                };
              }
            }
          }
        }

        return {
          nodeId: draggedId,
          dx,
          dy,
          targetX,
          targetY,
          moveSubtree,
          movingIds,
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

    // Cancel active node drag on Escape
    useEffect(() => {
      if (!dragState) return;
      const onKey = (e: KeyboardEvent) => {
        if (e.key === 'Escape') {
          e.preventDefault();
          clearNodeDrag();
          markInteracting(false);
        }
      };
      window.addEventListener('keydown', onKey);
      return () => window.removeEventListener('keydown', onKey);
    }, [clearNodeDrag, dragState, markInteracting]);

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

        const worldStart = screenToWorld(e.clientX, e.clientY);
        const nodeObj = docRef.current.nodes[nodeId];
        const grabOffsetX = nodeObj ? worldStart.x - nodeObj.position.x : 0;
        const grabOffsetY = nodeObj ? worldStart.y - nodeObj.position.y : 0;
        const entry: NonNullable<typeof nodeDragRef.current> = {
          pointerId: e.pointerId,
          nodeId,
          pointerType: e.pointerType,
          startX: e.clientX,
          startY: e.clientY,
          grabOffsetX,
          grabOffsetY,
          active: false,
          longPressTimer: null,
          latestState: null,
        };

        if (e.pointerType === 'touch') {
          entry.longPressTimer = window.setTimeout(() => {
            if (!nodeDragRef.current || nodeDragRef.current.pointerId !== e.pointerId) return;
            nodeDragRef.current.active = true;
            const w = screenToWorld(entry.startX, entry.startY);
            const st = computeDropHit(
              nodeId,
              w.x,
              w.y,
              entry.grabOffsetX,
              entry.grabOffsetY,
              true,
            );
            nodeDragRef.current.latestState = st;
            setDragState(st);
            markInteracting(true);
            if (typeof navigator !== 'undefined' && typeof navigator.vibrate === 'function') {
              navigator.vibrate(8);
            }
          }, 300);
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

        const nextZoom = clampZoom(pinch.origZoom * (dist / pinch.dist));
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

      // Node dragging (free positioning + reparenting + sibling reorder)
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
          } else if (moveDist > 5) {
            nd.active = true;
            userInteractedForMapRef.current = true;
            markInteracting(true);
          } else {
            return;
          }
        }

        const w = screenToWorld(e.clientX, e.clientY);
        const st = computeDropHit(
          nd.nodeId,
          w.x,
          w.y,
          nd.grabOffsetX,
          nd.grabOffsetY,
          !e.altKey,
        );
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
          } else if (Math.hypot(latest.dx, latest.dy) > 1) {
            onSetNodePosition(
              nodeId,
              {
                x: Math.round(latest.targetX),
                y: Math.round(latest.targetY),
              },
              latest.moveSubtree,
            );
            onSelectNode(nodeId);
          }
        } else {
          // Regular tap / click on node
          const now = Date.now();
          const prevTap = lastNodeTapRef.current;
          if (
            pType === 'touch' &&
            prevTap &&
            prevTap.nodeId === nodeId &&
            now - prevTap.time < 340 &&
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

    const handleDoubleClickNode = useCallback(
      (e: React.MouseEvent, nodeId: string) => {
        e.stopPropagation();
        if (connectFromId) return;
        onSelectNode(nodeId);
        onStartEditing(nodeId);
      },
      [connectFromId, onSelectNode, onStartEditing],
    );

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

    // Live display positions (applying active drag delta to dragged node & subtree)
    const displayPosOf = useCallback(
      (node: MindmapNode): Point => {
        if (dragState && dragState.movingIds.has(node.id)) {
          return {
            x: node.position.x + dragState.dx,
            y: node.position.y + dragState.dy,
          };
        }
        return node.position;
      },
      [dragState],
    );

    // Edges list (parent -> child cubic Bezier per DESIGN.md §4.3, adaptive for free positions)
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

        const parentPos = displayPosOf(parent);
        const nodePos = displayPosOf(node);

        const depth = nodeDepths.get(id) ?? 1;
        const relX = nodePos.x - parentPos.x;
        const relY = nodePos.y - parentPos.y;
        const horizOverlap =
          Math.abs(relX) < (parent.size.width + node.size.width) * 0.42;
        const vertSeparated =
          Math.abs(relY) > (parent.size.height + node.size.height) * 0.55;

        let d: string;
        if (horizOverlap && vertSeparated) {
          const isAbove = relY < 0;
          const p0x = parentPos.x;
          const p0y =
            parentPos.y + (isAbove ? -parent.size.height / 2 : parent.size.height / 2);
          const p3x = nodePos.x;
          const p3y =
            nodePos.y + (isAbove ? node.size.height / 2 : -node.size.height / 2);
          const vdy = p3y - p0y;
          d = `M ${p0x} ${p0y} C ${p0x} ${p0y + 0.5 * vdy} ${p3x} ${p3y - 0.5 * vdy} ${p3x} ${p3y}`;
        } else {
          const isLeft = Math.abs(relX) > 1 ? relX < 0 : node.side === 'left';
          const p0x =
            parentPos.x + (isLeft ? -parent.size.width / 2 : parent.size.width / 2);
          const p0y = parentPos.y;
          const p3x =
            nodePos.x + (isLeft ? node.size.width / 2 : -node.size.width / 2);
          const p3y = nodePos.y;
          const dx = p3x - p0x;
          const p1x = p0x + 0.5 * dx;
          const p2x = p3x - 0.5 * dx;
          d = `M ${p0x} ${p0y} C ${p1x} ${p0y} ${p2x} ${p3y} ${p3x} ${p3y}`;
        }

        const strokeWidth = depth === 1 ? 3 : depth === 2 ? 2 : 1.5;
        const effColor = effectiveColors.get(id) ?? null;
        const progress = taskProgressMap.get(id) ?? { done: 0, total: 0 };
        const nodeDone =
          (node.task !== null && node.task.checked && (progress.total === 0 || progress.done === progress.total)) ||
          (node.task === null && progress.total > 0 && progress.done === progress.total);

        result.push({
          id: `${parent.id}__${node.id}`,
          d,
          strokeWidth,
          colorClass: getBranchColorClass(effColor),
          done: nodeDone,
        });
      }
      return result;
    }, [
      displayPosOf,
      doc.nodes,
      effectiveColors,
      nodeDepths,
      taskProgressMap,
      visibleIds,
      visibleSet,
    ]);

    // Visible cross-links
    const visibleCrossLinks = useMemo(() => {
      const rawRoot = doc.nodes[doc.rootId] ?? null;
      const rootNode = rawRoot ? { ...rawRoot, position: displayPosOf(rawRoot) } : null;
      return doc.crossLinks
        .filter((l) => visibleSet.has(l.fromId) && visibleSet.has(l.toId))
        .map((link) => {
          const rawFrom = doc.nodes[link.fromId]!;
          const rawTo = doc.nodes[link.toId]!;
          const from = { ...rawFrom, position: displayPosOf(rawFrom) };
          const to = { ...rawTo, position: displayPosOf(rawTo) };
          return {
            link,
            geom: getCrossLinkGeometry(from, to, rootNode),
          };
        });
    }, [displayPosOf, doc.crossLinks, doc.nodes, doc.rootId, visibleSet]);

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
    const isReparentingDrag = Boolean(dragState?.dropTargetId || dragState?.insertLine);

    return (
      <div
        ref={containerRef}
        className={`mm-canvas${spaceHeld ? ' is-pan-cursor' : ''}${connectFromId ? ' is-connect-mode' : ''}`}
        role="tree"
        aria-label={doc.title}
        onPointerDown={handlePointerDownCanvas}
        onPointerMove={handlePointerMoveCanvas}
        onPointerUp={handlePointerUpOrCancel}
        onPointerCancel={handlePointerUpOrCancel}
        onContextMenu={(e) => e.preventDefault()}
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
            const displayPos = displayPosOf(node);
            const isDraggedRoot = dragState?.nodeId === id;
            const isSubtreeDragged = Boolean(
              dragState && !isDraggedRoot && dragState.movingIds.has(id),
            );

            return (
              <NodeCard
                key={id}
                mapId={doc.id}
                node={node}
                displayX={displayPos.x}
                displayY={displayPos.y}
                depth={depth}
                effectiveColor={effectiveColor}
                progress={progress}
                hiddenCount={hiddenCount}
                isSelected={selectedNodeId === id}
                isEditing={editingNodeId === id}
                editingInitialText={editingNodeId === id ? editingInitialText : null}
                isDropTarget={dragState?.dropTargetId === id}
                isDragging={isDraggedRoot}
                isSubtreeDragging={isSubtreeDragged}
                isReparenting={isDraggedRoot && isReparentingDrag}
                isSearchMatch={searchMatchIds.has(id)}
                isActiveSearchMatch={activeSearchMatchId === id}
                isMobile={isMobile}
                onPointerDownNode={handlePointerDownNode}
                onContextMenuNode={handleContextMenuNode}
                onDoubleClickNode={handleDoubleClickNode}
                onToggleChecked={onToggleChecked}
                onToggleCollapse={onToggleCollapse}
                onOpenAttachment={onOpenAttachment}
                onCommitEdit={onCommitEdit}
                onCancelEdit={onCancelEdit}
                onEditDraftChange={onEditDraftChange}
                registerNodeElement={registerNodeElement}
                registerEditorActions={registerEditorActions}
              />
            );
          })}
        </div>
      </div>
    );
  },
);
