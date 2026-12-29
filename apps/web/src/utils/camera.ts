import type { MindmapDocument } from '@mindmap/core';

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

export const MIN_ZOOM = 0.25;
export const MAX_ZOOM = 3.0;
/** Jumping to a node (search, link) raises a smaller zoom to this, so its text can be read. */
export const JUMP_MIN_ZOOM = 0.75;

export function clampZoom(z: number): number {
  return Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, z));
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
  /** iPhone, first view of a map: keep a readable zoom centered on the root instead of fitting everything. */
  readable?: boolean;
  /** Center this node (e.g. a search hit) instead of the root / the whole map. */
  focusNodeId?: string | null;
}

/** Camera that shows the map inside the area not covered by floating bars. */
export function computeFitCamera({
  doc,
  visibleIds,
  viewport,
  insets,
  readable = false,
  focusNodeId = null,
}: FitCameraOptions): CameraState {
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;

  for (const id of visibleIds) {
    const n = doc.nodes[id];
    if (!n) continue;
    const hw = n.size.width / 2;
    const hh = n.size.height / 2;
    minX = Math.min(minX, n.position.x - hw);
    minY = Math.min(minY, n.position.y - hh);
    maxX = Math.max(maxX, n.position.x + hw);
    maxY = Math.max(maxY, n.position.y + hh);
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
  const fitZoom = readable
    ? Math.max(0.72, Math.min(1.0, rawZoom))
    : clampZoom(Math.min(1, rawZoom));
  const zoom = focusNode ? Math.max(JUMP_MIN_ZOOM, fitZoom) : fitZoom;

  const anchor =
    focusNode?.position ??
    (readable
      ? doc.nodes[doc.rootId]?.position ?? { x: 0, y: 0 }
      : { x: (minX + maxX) / 2, y: (minY + maxY) / 2 });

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
