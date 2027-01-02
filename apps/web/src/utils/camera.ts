import {
  computeCrossLinkRoutes,
  rectOfNode,
  type MindmapDocument,
  type Rect,
} from '@mindmap/core';

export interface CameraState {
  tx: number;
  ty: number;
  zoom: number;
}

export interface CanvasInsets {
  left: number;
  right: number;
  top: number;
  bottom: number;
}

export const FIT_MIN_ZOOM = 0.1;
export const MIN_ZOOM = 0.25;
export const MAX_ZOOM = 3.0;
/** First view on desktop never starts below this zoom (D-02). */
export const DESKTOP_INITIAL_MIN_ZOOM = 0.6;
/** Jumping to a node (search, link) raises a smaller zoom to this, so its text can be read. */
export const JUMP_MIN_ZOOM = 0.75;
export const ZOOM_STEPS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3] as const;

export function clampZoom(z: number, min = MIN_ZOOM): number {
  return Math.max(min, Math.min(MAX_ZOOM, z));
}

/** Next zoom-in button step. From below 25 % (after Fit), steps directly to 25 % (D-02). */
export function stepZoomIn(current: number): number {
  if (current < MIN_ZOOM - 0.005) return MIN_ZOOM;
  return ZOOM_STEPS.find((s) => s > current + 0.02) ?? MAX_ZOOM;
}

/** Next zoom-out button step. At or below 25 %, does nothing (D-02). */
export function stepZoomOut(current: number): number {
  if (current <= MIN_ZOOM + 0.005) return current;
  for (let i = ZOOM_STEPS.length - 1; i >= 0; i--) {
    if (ZOOM_STEPS[i]! < current - 0.02) return ZOOM_STEPS[i]!;
  }
  return MIN_ZOOM;
}

/** Clamps manual continuous zoom (Ctrl+wheel, pinch) to 25 %–300 % without jumping when below 25 %. */
export function clampManualZoom(current: number, rawTarget: number): number {
  if (current < MIN_ZOOM) {
    if (rawTarget <= current) return current;
    return Math.min(MAX_ZOOM, rawTarget);
  }
  return clampZoom(rawTarget, MIN_ZOOM);
}

type WheelLike = Pick<WheelEvent, 'deltaX' | 'deltaY' | 'deltaMode'>;

/** Wheel movement in pixels. Some browsers and mice report lines or pages. */
export function wheelPixels(e: WheelLike, pageHeight: number): { x: number; y: number } {
  const unit = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? pageHeight : 1;
  return { x: e.deltaX * unit, y: e.deltaY * unit };
}

/** Zoom factor for Ctrl + wheel. One notch of a mouse is a small step, pinching stays continuous. */
export function wheelZoomFactor(deltaY: number): number {
  return Math.exp(-Math.max(-25, Math.min(25, deltaY)) * 0.008);
}

export interface FitCameraOptions {
  doc: MindmapDocument;
  visibleIds: string[];
  viewport: { width: number; height: number };
  insets: CanvasInsets;
  /** iPhone, first view of a map: the root and its main branches in a readable size instead of everything. */
  readable?: boolean;
  /** 'fit': explicit Fit (down to 10 %). 'initial': first desktop view (>= 60 %, root centered if larger). */
  mode?: 'fit' | 'initial';
  /** Center this node (e.g. a search hit) instead of the root / the whole map. */
  focusNodeId?: string | null;
}

/** Smallest zoom of the first view on the iPhone. */
const READABLE_MIN_ZOOM = 0.6;

/**
 * The first view on the iPhone: root at the left edge, the whole width of the main branches next to it.
 * Mirrored if all of them are on the left.
 */
function computeReadableCamera(
  doc: MindmapDocument,
  visibleIds: string[],
  area: { left: number; top: number; width: number; height: number },
): CameraState | null {
  const root = doc.nodes[doc.rootId];
  if (!root) return null;
  const branches = visibleIds.flatMap((id) => {
    const node = doc.nodes[id];
    return node?.parentId === doc.rootId ? node : [];
  });
  const right = branches.filter((n) => n.side !== 'left');
  const shown = right.length > 0 ? right : branches;
  const centerY = area.top + area.height / 2;
  if (shown.length === 0) {
    const zoom = Math.max(READABLE_MIN_ZOOM, Math.min(1, area.width / root.size.width));
    return {
      zoom,
      tx: area.left + area.width / 2 - root.position.x * zoom,
      ty: centerY - root.position.y * zoom,
    };
  }

  const direction = right.length > 0 ? 1 : -1;
  const rootEdge = root.position.x - (direction * root.size.width) / 2;
  const reach = (n: NodeBox) => direction * (n.position.x - rootEdge) + n.size.width / 2;
  const width = Math.max(...[root, ...shown].map(reach));
  const halfHeight = Math.max(
    ...[root, ...shown].map((n) => Math.abs(n.position.y - root.position.y) + n.size.height / 2),
  );
  const forWidth = area.width / width;
  const forAll = Math.min(forWidth, area.height / (2 * halfHeight));
  // Many branches do not fit in height. Then they are not made smaller for it, there is more to scroll
  const wanted = forAll >= READABLE_MIN_ZOOM ? forAll : forWidth;
  const zoom = Math.max(READABLE_MIN_ZOOM, Math.min(1, wanted));
  const screenEdge = direction === 1 ? area.left : area.left + area.width;
  return { zoom, tx: screenEdge - rootEdge * zoom, ty: centerY - root.position.y * zoom };
}

/** Camera that shows the map inside the area not covered by floating bars. */
export function computeFitCamera({
  doc,
  visibleIds,
  viewport,
  insets,
  readable = false,
  mode = 'fit',
  focusNodeId = null,
}: FitCameraOptions): CameraState {
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;

  const nodeRects = new Map<string, Rect>();
  for (const id of visibleIds) {
    const n = doc.nodes[id];
    if (!n) continue;
    const r = rectOfNode(n);
    nodeRects.set(id, r);
    minX = Math.min(minX, r.left);
    minY = Math.min(minY, r.top);
    maxX = Math.max(maxX, r.right);
    maxY = Math.max(maxY, r.bottom);
  }

  if (doc.crossLinks.length > 0 && nodeRects.size > 0) {
    for (const route of computeCrossLinkRoutes(doc.crossLinks, nodeRects)) {
      minX = Math.min(minX, route.bounds.left);
      minY = Math.min(minY, route.bounds.top);
      maxX = Math.max(maxX, route.bounds.right);
      maxY = Math.max(maxY, route.bounds.bottom);
    }
  }

  if (!Number.isFinite(minX)) {
    minX = -100;
    maxX = 100;
    minY = -40;
    maxY = 40;
  }

  const availW = Math.max(120, viewport.width - insets.left - insets.right);
  const availH = Math.max(120, viewport.height - insets.top - insets.bottom);
  const rawZoom = Math.min(
    availW / Math.max(160, maxX - minX),
    availH / Math.max(80, maxY - minY),
  );
  const focusNode =
    focusNodeId && visibleIds.includes(focusNodeId) ? doc.nodes[focusNodeId] : undefined;
  const readableCamera = readable
    ? computeReadableCamera(doc, visibleIds, {
        left: insets.left,
        top: insets.top,
        width: availW,
        height: availH,
      })
    : null;
  if (readableCamera && !focusNode) return readableCamera;

  if (mode === 'initial' && !focusNode && rawZoom < DESKTOP_INITIAL_MIN_ZOOM) {
    const zoom = DESKTOP_INITIAL_MIN_ZOOM;
    const rootPos = doc.nodes[doc.rootId]?.position ?? {
      x: (minX + maxX) / 2,
      y: (minY + maxY) / 2,
    };
    return {
      zoom,
      tx: insets.left + availW / 2 - rootPos.x * zoom,
      ty: insets.top + availH / 2 - rootPos.y * zoom,
    };
  }

  const fitZoom = readableCamera?.zoom ?? clampZoom(Math.min(1, rawZoom), FIT_MIN_ZOOM);
  const zoom = focusNode ? Math.max(JUMP_MIN_ZOOM, fitZoom) : fitZoom;

  const anchor = focusNode?.position ?? { x: (minX + maxX) / 2, y: (minY + maxY) / 2 };

  return {
    zoom,
    tx: insets.left + availW / 2 - anchor.x * zoom,
    ty: insets.top + availH / 2 - anchor.y * zoom,
  };
}

export interface WaitForNodeFontsOptions {
  /** Continue after this time at the latest, even if fonts are still loading. */
  maxWaitMs: number;
  /** Called exactly once, unless cancelled before. */
  onReady: () => void;
}

/**
 * Waits until node sizes can be measured with their real fonts. Returns a cancel function.
 * Call it after the nodes are in the DOM.
 */
export function waitForNodeFonts({ maxWaitMs, onReady }: WaitForNodeFontsOptions): () => void {
  let done = false;
  const finish = () => {
    if (done) return;
    done = true;
    clearTimeout(timer);
    onReady();
  };
  const timer = setTimeout(finish, maxWaitMs);
  // Ask for the node font explicitly: "ready" alone may resolve before its download has started.
  // By then the first layout has also requested the formula fonts, which "ready" covers.
  document.fonts
    .load('16px Inter')
    .then(() => document.fonts.ready)
    // The browser applies a loaded font with the next frame, measuring earlier may see the fallback font
    .then(() => new Promise((resolve) => requestAnimationFrame(resolve)))
    .then(finish, finish);
  return () => {
    done = true;
    clearTimeout(timer);
  };
}

export interface NodeBox {
  position: { x: number; y: number };
  size: { width: number; height: number };
}

export interface ScreenArea {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

/** Distance that brings from..to into min..max. What does not fit shows its start, or its end. */
function shiftInto(from: number, to: number, min: number, max: number, showEnd = false): number {
  if (to - from > max - min) return showEnd ? max - to : min - from;
  return from < min ? min - from : to > max ? max - to : 0;
}

/**
 * Moves the camera as little as possible so that a node is inside an area of the screen. A zoom below
 * `minZoom` is raised around the node. Returns the same object if there is nothing to do.
 */
export function revealNode(
  camera: CameraState,
  node: NodeBox,
  area: ScreenArea,
  { minZoom = 0, showEnd = false }: { minZoom?: number; showEnd?: boolean } = {},
): CameraState {
  const zoom = clampZoom(Math.max(camera.zoom, minZoom), Math.min(MIN_ZOOM, camera.zoom));
  const x = node.position.x * camera.zoom + camera.tx;
  const y = node.position.y * camera.zoom + camera.ty;
  const halfW = (node.size.width * zoom) / 2;
  const halfH = (node.size.height * zoom) / 2;
  const dx = shiftInto(x - halfW, x + halfW, area.left, area.right);
  const dy = shiftInto(y - halfH, y + halfH, area.top, area.bottom, showEnd);
  if (zoom === camera.zoom && dx === 0 && dy === 0) return camera;
  return { zoom, tx: x + dx - node.position.x * zoom, ty: y + dy - node.position.y * zoom };
}

/**
 * What to do after the browser has scrolled the canvas to show the field that is being typed into. `camera` is
 * where it is going to be, while `isMoving` the browser has measured a place on the way there. Returns null if the
 * edited node would be outside and has to be brought into view.
 */
export function cameraAfterScroll(
  camera: CameraState,
  isMoving: boolean,
  scroll: { left: number; top: number },
  node: NodeBox | undefined,
  area: ScreenArea,
): CameraState | null {
  const fits = node && node.size.height * camera.zoom <= area.bottom - area.top;
  if (fits && revealNode(camera, node, area) !== camera) return null;
  if (isMoving) return camera;
  return { ...camera, tx: camera.tx - scroll.left, ty: camera.ty - scroll.top };
}

/** A camera described by a node, so it still fits after a new layout or in another window size. */
export interface ViewAnchor {
  nodeId: string;
  /** Middle of the node on the screen, measured from the middle of the canvas. */
  dx: number;
  dy: number;
  zoom: number;
}

interface Viewport {
  width: number;
  height: number;
}

/** Describes the camera by the node closest to the middle of the canvas. */
export function anchorOf(
  camera: CameraState,
  doc: MindmapDocument,
  nodeIds: string[],
  { width, height }: Viewport,
): ViewAnchor | null {
  let closest: ViewAnchor | null = null;
  for (const nodeId of nodeIds) {
    const node = doc.nodes[nodeId];
    if (!node) continue;
    const dx = node.position.x * camera.zoom + camera.tx - width / 2;
    const dy = node.position.y * camera.zoom + camera.ty - height / 2;
    if (!closest || Math.hypot(dx, dy) < Math.hypot(closest.dx, closest.dy)) {
      closest = { nodeId, dx, dy, zoom: camera.zoom };
    }
  }
  return closest;
}

/** The camera for an anchor, null if its node is not there any more. */
export function cameraAt(
  anchor: ViewAnchor,
  doc: MindmapDocument,
  visibleIds: string[],
  { width, height }: Viewport,
): CameraState | null {
  const node = visibleIds.includes(anchor.nodeId) ? doc.nodes[anchor.nodeId] : undefined;
  if (!node) return null;
  const zoom = clampZoom(anchor.zoom, FIT_MIN_ZOOM);
  return {
    zoom,
    tx: width / 2 + anchor.dx - node.position.x * zoom,
    ty: height / 2 + anchor.dy - node.position.y * zoom,
  };
}
