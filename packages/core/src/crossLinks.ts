import type { CrossLink, MindmapDocument, MindmapNode, Point, Rect } from './types.js';

export type PortSide = 'top' | 'right' | 'bottom' | 'left';
export type CrossLinkEnd = 'from' | 'to';

export interface BezierCurveData {
  start: Point;
  control1: Point;
  control2: Point;
  end: Point;
}

export interface CrossLinkInput {
  id: string;
  fromId: string;
  toId: string;
  label?: string;
}

export interface CrossLinkPreferredSides {
  fromSide: PortSide;
  toSide: PortSide;
}

export interface CrossLinkRoute {
  id: string;
  fromId: string;
  toId: string;
  fromSide: PortSide;
  toSide: PortSide;
  curve: BezierCurveData;
  midpoint: Point;
  labelPoint: Point;
  labelRect: Rect | null;
  arrowLeft: Point;
  arrowRight: Point;
  bounds: Rect;
}

export interface ComputeCrossLinkRoutesOptions {
  /** Previous sides per link id, used while dragging to prevent side flickering. */
  preferredSides?: ReadonlyMap<string, CrossLinkPreferredSides>;
  /** Route around intermediate nodes when simple and collision-free (default: true). */
  avoidObstacles?: boolean;
}

export type CrossLinkReconnectReason = 'same-node' | 'duplicate' | 'missing';

export interface CrossLinkReconnectValidation {
  ok: boolean;
  unchanged?: boolean;
  reason?: CrossLinkReconnectReason;
  message?: string;
}

export const CROSS_LINK_SIDE_HYSTERESIS = 24.0;
export const CROSS_LINK_DIRECTION_HYSTERESIS = 8.0;
export const CROSS_LINK_HIT_TOLERANCE_PT = 8.0;
export const CROSS_LINK_TOUCH_HIT_TOLERANCE_PT = 22.0;
export const CROSS_LINK_HANDLE_RADIUS_PT = 6.0;

const PORT_CORNER_INSET_MAX = 14.0;
const PORT_CORNER_INSET_RATIO = 0.22;
const PORT_MAX_SPACING = 18.0;
const PARALLEL_BOW_STEP = 36.0;
const OBSTACLE_CLEARANCE = 34.0;
const OBSTACLE_PAD = 3.0;
const MAX_OBSTACLE_AVOIDANCE_DIST = 2500.0;
const SELF_INSET = 1.5;
const ARROW_LENGTH = 8.0;
const ARROW_HALF_WIDTH = 4.2;
const HANDLE_PAD = 12.0;
const LABEL_HEIGHT = 22.0;
const LABEL_GAP = 4.0;
const LABEL_CANDIDATE_TS = [0.5, 0.38, 0.62, 0.28, 0.72] as const;

export function rectOfNode(node: Pick<MindmapNode, 'position' | 'size'>): Rect {
  const hw = node.size.width / 2;
  const hh = node.size.height / 2;
  return {
    left: node.position.x - hw,
    top: node.position.y - hh,
    right: node.position.x + hw,
    bottom: node.position.y + hh,
  };
}

function rectMidX(r: Rect): number {
  return (r.left + r.right) / 2;
}

function rectMidY(r: Rect): number {
  return (r.top + r.bottom) / 2;
}

function rectWidth(r: Rect): number {
  return r.right - r.left;
}

function rectHeight(r: Rect): number {
  return r.bottom - r.top;
}

function rectsTouch(a: Rect, b: Rect): boolean {
  return a.left <= b.right && a.right >= b.left && a.top <= b.bottom && a.bottom >= b.top;
}

function expandRect(r: Rect, pad: number): Rect {
  return {
    left: r.left - pad,
    top: r.top - pad,
    right: r.right + pad,
    bottom: r.bottom + pad,
  };
}

function unionRect(a: Rect, b: Rect): Rect {
  return {
    left: Math.min(a.left, b.left),
    top: Math.min(a.top, b.top),
    right: Math.max(a.right, b.right),
    bottom: Math.max(a.bottom, b.bottom),
  };
}

function pointInRect(p: Point, r: Rect): boolean {
  return p.x >= r.left && p.x <= r.right && p.y >= r.top && p.y <= r.bottom;
}

function outwardNormal(side: PortSide): Point {
  switch (side) {
    case 'top':
      return { x: 0, y: -1 };
    case 'right':
      return { x: 1, y: 0 };
    case 'bottom':
      return { x: 0, y: 1 };
    case 'left':
      return { x: -1, y: 0 };
  }
}

function isHorizontalSide(side: PortSide): boolean {
  return side === 'left' || side === 'right';
}

function sideAnchor(rect: Rect, side: PortSide, offset = 0): Point {
  switch (side) {
    case 'top':
      return { x: rectMidX(rect) + offset, y: rect.top };
    case 'bottom':
      return { x: rectMidX(rect) + offset, y: rect.bottom };
    case 'left':
      return { x: rect.left, y: rectMidY(rect) + offset };
    case 'right':
      return { x: rect.right, y: rectMidY(rect) + offset };
  }
}

export function bezierPoint(curve: BezierCurveData, t: number): Point {
  const u = 1 - t;
  const a = u * u * u;
  const b = 3 * u * u * t;
  const c = 3 * u * t * t;
  const d = t * t * t;
  return {
    x: a * curve.start.x + b * curve.control1.x + c * curve.control2.x + d * curve.end.x,
    y: a * curve.start.y + b * curve.control1.y + c * curve.control2.y + d * curve.end.y,
  };
}

export function bezierDerivative(curve: BezierCurveData, t: number): Point {
  const u = 1 - t;
  const a = 3 * u * u;
  const b = 6 * u * t;
  const c = 3 * t * t;
  return {
    x:
      a * (curve.control1.x - curve.start.x) +
      b * (curve.control2.x - curve.control1.x) +
      c * (curve.end.x - curve.control2.x),
    y:
      a * (curve.control1.y - curve.start.y) +
      b * (curve.control2.y - curve.control1.y) +
      c * (curve.end.y - curve.control2.y),
  };
}

/** Exact analytic axis-aligned bounding box of a cubic Bézier curve (both X and Y extrema). */
export function bezierExactBounds(curve: BezierCurveData): Rect {
  let minX = Math.min(curve.start.x, curve.end.x);
  let maxX = Math.max(curve.start.x, curve.end.x);
  let minY = Math.min(curve.start.y, curve.end.y);
  let maxY = Math.max(curve.start.y, curve.end.y);

  const include = (p: Point) => {
    if (p.x < minX) minX = p.x;
    if (p.x > maxX) maxX = p.x;
    if (p.y < minY) minY = p.y;
    if (p.y > maxY) maxY = p.y;
  };

  const solveAxis = (p0: number, p1: number, p2: number, p3: number) => {
    const a = 3 * (-p0 + 3 * p1 - 3 * p2 + p3);
    const b = 6 * (p0 - 2 * p1 + p2);
    const c = 3 * (p1 - p0);
    if (Math.abs(a) < 1e-9) {
      if (Math.abs(b) > 1e-9) {
        const t = -c / b;
        if (t > 0 && t < 1) include(bezierPoint(curve, t));
      }
      return;
    }
    const disc = b * b - 4 * a * c;
    if (disc >= 0) {
      const s = Math.sqrt(disc);
      const t1 = (-b - s) / (2 * a);
      const t2 = (-b + s) / (2 * a);
      if (t1 > 0 && t1 < 1) include(bezierPoint(curve, t1));
      if (t2 > 0 && t2 < 1) include(bezierPoint(curve, t2));
    }
  };

  solveAxis(curve.start.x, curve.control1.x, curve.control2.x, curve.end.x);
  solveAxis(curve.start.y, curve.control1.y, curve.control2.y, curve.end.y);

  return { left: minX, top: minY, right: maxX, bottom: maxY };
}

export function bezierSvgPath(curve: BezierCurveData): string {
  return `M ${curve.start.x} ${curve.start.y} C ${curve.control1.x} ${curve.control1.y} ${curve.control2.x} ${curve.control2.y} ${curve.end.x} ${curve.end.y}`;
}

/** Zero-allocation Liang-Barsky exact segment-vs-AABB intersection test. */
function segmentIntersectsBox(
  ax: number,
  ay: number,
  bx: number,
  by: number,
  left: number,
  top: number,
  right: number,
  bottom: number,
): boolean {
  if (
    (ax > bx ? ax : bx) < left ||
    (ax < bx ? ax : bx) > right ||
    (ay > by ? ay : by) < top ||
    (ay < by ? ay : by) > bottom
  ) {
    return false;
  }
  const dx = bx - ax;
  const dy = by - ay;
  let t0 = 0;
  let t1 = 1;

  if (Math.abs(dx) < 1e-12) {
    if (ax < left || ax > right) return false;
  } else {
    const invDx = 1 / dx;
    let tx1 = (left - ax) * invDx;
    let tx2 = (right - ax) * invDx;
    if (tx1 > tx2) {
      const tmp = tx1;
      tx1 = tx2;
      tx2 = tmp;
    }
    if (tx1 > t0) t0 = tx1;
    if (tx2 < t1) t1 = tx2;
    if (t0 > t1) return false;
  }

  if (Math.abs(dy) < 1e-12) {
    if (ay < top || ay > bottom) return false;
  } else {
    const invDy = 1 / dy;
    let ty1 = (top - ay) * invDy;
    let ty2 = (bottom - ay) * invDy;
    if (ty1 > ty2) {
      const tmp = ty1;
      ty1 = ty2;
      ty2 = tmp;
    }
    if (ty1 > t0) t0 = ty1;
    if (ty2 < t1) t1 = ty2;
    if (t0 > t1) return false;
  }

  return true;
}

function curveIntersectsRect(curve: BezierCurveData, rect: Rect, segments = 10): boolean {
  if (rect.left >= rect.right || rect.top >= rect.bottom) return false;
  const cBounds = bezierExactBounds(curve);
  if (!rectsTouch(cBounds, rect)) return false;
  let prevX = curve.start.x;
  let prevY = curve.start.y;
  const s0x = curve.start.x;
  const s0y = curve.start.y;
  const c1x = curve.control1.x;
  const c1y = curve.control1.y;
  const c2x = curve.control2.x;
  const c2y = curve.control2.y;
  const e3x = curve.end.x;
  const e3y = curve.end.y;
  for (let i = 1; i <= segments; i++) {
    const t = i / segments;
    const u = 1 - t;
    const a = u * u * u;
    const b = 3 * u * u * t;
    const c = 3 * u * t * t;
    const d = t * t * t;
    const nextX = a * s0x + b * c1x + c * c2x + d * e3x;
    const nextY = a * s0y + b * c1y + c * c2y + d * e3y;
    if (segmentIntersectsBox(prevX, prevY, nextX, nextY, rect.left, rect.top, rect.right, rect.bottom)) {
      return true;
    }
    prevX = nextX;
    prevY = nextY;
  }
  return false;
}

function curveEntersOwnNode(curve: BezierCurveData, rect: Rect): boolean {
  const w = rectWidth(rect);
  const h = rectHeight(rect);
  const insetX = Math.min(SELF_INSET, w * 0.25);
  const insetY = Math.min(SELF_INSET, h * 0.25);
  const inner: Rect = {
    left: rect.left + insetX,
    top: rect.top + insetY,
    right: rect.right - insetX,
    bottom: rect.bottom - insetY,
  };
  return curveIntersectsRect(curve, inner, 12);
}

function approxCurveLength(curve: BezierCurveData): number {
  let len = 0;
  let prev = curve.start;
  for (let i = 1; i <= 8; i++) {
    const next = bezierPoint(curve, i / 8);
    len += Math.hypot(next.x - prev.x, next.y - prev.y);
    prev = next;
  }
  return len;
}

function computeArrowWings(curve: BezierCurveData): { arrowLeft: Point; arrowRight: Point } {
  let tx = 3 * (curve.end.x - curve.control2.x);
  let ty = 3 * (curve.end.y - curve.control2.y);
  let tLen = Math.hypot(tx, ty);
  if (tLen < 1e-6) {
    const nearEnd = bezierPoint(curve, 0.99);
    tx = curve.end.x - nearEnd.x;
    ty = curve.end.y - nearEnd.y;
    tLen = Math.hypot(tx, ty);
  }
  if (tLen < 1e-6) {
    tx = curve.end.x - curve.start.x;
    ty = curve.end.y - curve.start.y;
    tLen = Math.hypot(tx, ty) || 1;
  }
  const ux = tx / tLen;
  const uy = ty / tLen;
  return {
    arrowLeft: {
      x: curve.end.x - ux * ARROW_LENGTH - uy * ARROW_HALF_WIDTH,
      y: curve.end.y - uy * ARROW_LENGTH + ux * ARROW_HALF_WIDTH,
    },
    arrowRight: {
      x: curve.end.x - ux * ARROW_LENGTH + uy * ARROW_HALF_WIDTH,
      y: curve.end.y - uy * ARROW_LENGTH - ux * ARROW_HALF_WIDTH,
    },
  };
}

/** Lightweight uniform spatial grid over node rectangles for fast obstacle queries. */
class ObstacleGrid {
  readonly ids: string[];
  readonly rects: Rect[];
  private readonly bounds: Rect;
  private readonly cellSize: number;
  private readonly columns: number;
  private readonly rows: number;
  private readonly starts: Int32Array;
  private readonly entries: Int32Array;
  private readonly stamps: Int32Array;
  private currentStamp = 0;

  constructor(nodeRects: ReadonlyMap<string, Rect>) {
    this.ids = [];
    this.rects = [];
    let minX = Infinity;
    let minY = Infinity;
    let maxX = -Infinity;
    let maxY = -Infinity;

    nodeRects.forEach((r, id) => {
      this.ids.push(id);
      this.rects.push(r);
      if (r.left < minX) minX = r.left;
      if (r.top < minY) minY = r.top;
      if (r.right > maxX) maxX = r.right;
      if (r.bottom > maxY) maxY = r.bottom;
    });

    if (this.ids.length === 0 || !Number.isFinite(minX)) {
      this.bounds = { left: 0, top: 0, right: 0, bottom: 0 };
      this.cellSize = 256;
      this.columns = 0;
      this.rows = 0;
      this.starts = new Int32Array(1);
      this.entries = new Int32Array(0);
      this.stamps = new Int32Array(0);
      return;
    }

    this.bounds = { left: minX, top: minY, right: maxX, bottom: maxY };
    const w = maxX - minX;
    const h = maxY - minY;
    let cellSize = 256;
    const limit = Math.max(1024, this.ids.length * 4);
    while ((w / cellSize + 1) * (h / cellSize + 1) > limit) {
      cellSize *= 2;
    }
    this.cellSize = cellSize;
    this.columns = Math.floor(w / cellSize) + 1;
    this.rows = Math.floor(h / cellSize) + 1;

    const cellCount = this.columns * this.rows;
    const counts = new Int32Array(cellCount + 1);
    for (let i = 0; i < this.rects.length; i++) {
      this.forEachCell(this.rects[i]!, (c) => {
        counts[c + 1] = counts[c + 1]! + 1;
      });
    }
    for (let c = 1; c < counts.length; c++) {
      counts[c] = counts[c]! + counts[c - 1]!;
    }
    this.starts = new Int32Array(counts);
    this.entries = new Int32Array(counts[cellCount]!);
    for (let i = 0; i < this.rects.length; i++) {
      this.forEachCell(this.rects[i]!, (c) => {
        const pos = counts[c]!;
        this.entries[pos] = i;
        counts[c] = pos + 1;
      });
    }
    this.stamps = new Int32Array(this.ids.length);
  }

  private cellIndex(value: number, start: number, count: number): number {
    const pos = (value - start) / this.cellSize;
    if (pos >= count) return count - 1;
    if (pos <= 0) return 0;
    return Math.floor(pos);
  }

  private forEachCell(area: Rect, fn: (cell: number) => void): void {
    if (
      this.columns === 0 ||
      area.right < this.bounds.left ||
      area.left > this.bounds.right ||
      area.bottom < this.bounds.top ||
      area.top > this.bounds.bottom
    ) {
      return;
    }
    const left = this.cellIndex(area.left, this.bounds.left, this.columns);
    const right = this.cellIndex(area.right, this.bounds.left, this.columns);
    const top = this.cellIndex(area.top, this.bounds.top, this.rows);
    const bottom = this.cellIndex(area.bottom, this.bounds.top, this.rows);
    for (let row = top; row <= bottom; row++) {
      const rowBase = row * this.columns;
      for (let col = left; col <= right; col++) {
        fn(rowBase + col);
      }
    }
  }

  private nextStamp(): number {
    this.currentStamp += 1;
    if (this.currentStamp >= 0x7ffffff0) {
      this.stamps.fill(0);
      this.currentStamp = 1;
    }
    return this.currentStamp;
  }

  /** Evaluates how many distinct obstacle nodes (excluding fromId/toId) the curve hits, plus their union box. */
  inspectCurveObstacles(
    curve: BezierCurveData,
    fromId: string,
    toId: string,
    maxHits = Infinity,
  ): { count: number; hitBounds: Rect | null } {
    if (this.columns === 0) return { count: 0, hitBounds: null };
    const stamp = this.nextStamp();
    let count = 0;
    let minHitX = Infinity;
    let minHitY = Infinity;
    let maxHitX = -Infinity;
    let maxHitY = -Infinity;

    const segments = 8;
    let prevX = curve.start.x;
    let prevY = curve.start.y;
    const s0x = curve.start.x;
    const s0y = curve.start.y;
    const c1x = curve.control1.x;
    const c1y = curve.control1.y;
    const c2x = curve.control2.x;
    const c2y = curve.control2.y;
    const e3x = curve.end.x;
    const e3y = curve.end.y;

    for (let s = 1; s <= segments; s++) {
      const t = s / segments;
      const u = 1 - t;
      const a = u * u * u;
      const b = 3 * u * u * t;
      const c = 3 * u * t * t;
      const d = t * t * t;
      const nextX = a * s0x + b * c1x + c * c2x + d * e3x;
      const nextY = a * s0y + b * c1y + c * c2y + d * e3y;

      const sLeft = (prevX < nextX ? prevX : nextX) - OBSTACLE_PAD;
      const sRight = (prevX > nextX ? prevX : nextX) + OBSTACLE_PAD;
      const sTop = (prevY < nextY ? prevY : nextY) - OBSTACLE_PAD;
      const sBottom = (prevY > nextY ? prevY : nextY) + OBSTACLE_PAD;

      if (
        sRight >= this.bounds.left &&
        sLeft <= this.bounds.right &&
        sBottom >= this.bounds.top &&
        sTop <= this.bounds.bottom
      ) {
        const leftCol = this.cellIndex(sLeft, this.bounds.left, this.columns);
        const rightCol = this.cellIndex(sRight, this.bounds.left, this.columns);
        const topRow = this.cellIndex(sTop, this.bounds.top, this.rows);
        const bottomRow = this.cellIndex(sBottom, this.bounds.top, this.rows);

        for (let row = topRow; row <= bottomRow; row++) {
          const rowBase = row * this.columns;
          for (let col = leftCol; col <= rightCol; col++) {
            const cell = rowBase + col;
            const start = this.starts[cell]!;
            const end = this.starts[cell + 1]!;
            for (let pos = start; pos < end; pos++) {
              const idx = this.entries[pos]!;
              if (this.stamps[idx] === stamp) continue;
              const id = this.ids[idx]!;
              if (id === fromId || id === toId) {
                this.stamps[idx] = stamp;
                continue;
              }
              const r = this.rects[idx]!;
              if (
                segmentIntersectsBox(
                  prevX,
                  prevY,
                  nextX,
                  nextY,
                  r.left - OBSTACLE_PAD,
                  r.top - OBSTACLE_PAD,
                  r.right + OBSTACLE_PAD,
                  r.bottom + OBSTACLE_PAD,
                )
              ) {
                this.stamps[idx] = stamp;
                count += 1;
                if (r.left < minHitX) minHitX = r.left;
                if (r.top < minHitY) minHitY = r.top;
                if (r.right > maxHitX) maxHitX = r.right;
                if (r.bottom > maxHitY) maxHitY = r.bottom;
                if (count >= maxHits) {
                  return {
                    count,
                    hitBounds: { left: minHitX, top: minHitY, right: maxHitX, bottom: maxHitY },
                  };
                }
              }
            }
          }
        }
      }
      prevX = nextX;
      prevY = nextY;
    }

    return {
      count,
      hitBounds:
        count > 0 ? { left: minHitX, top: minHitY, right: maxHitX, bottom: maxHitY } : null,
    };
  }

  /** Counts how many nodes overlap `area` (excluding fromId/toId). */
  countRectObstacles(area: Rect, fromId: string, toId: string): number {
    if (this.columns === 0) return 0;
    const stamp = this.nextStamp();
    let count = 0;
    this.forEachCell(area, (cell) => {
      const start = this.starts[cell]!;
      const end = this.starts[cell + 1]!;
      for (let pos = start; pos < end; pos++) {
        const idx = this.entries[pos]!;
        if (this.stamps[idx] === stamp) continue;
        this.stamps[idx] = stamp;
        const id = this.ids[idx]!;
        if (id === fromId || id === toId) continue;
        if (rectsTouch(area, this.rects[idx]!)) count += 1;
      }
    });
    return count;
  }
}

function buildCurve(
  p0: Point,
  p3: Point,
  fromSide: PortSide,
  toSide: PortSide,
  archApex?: number,
  parallelBow = 0,
): BezierCurveData {
  const n0 = outwardNormal(fromSide);
  const n3 = outwardNormal(toSide);
  const dx = p3.x - p0.x;
  const dy = p3.y - p0.y;
  const dist = Math.hypot(dx, dy);

  let p1: Point;
  let p2: Point;

  if (fromSide === toSide) {
    // Same-side C-arch
    if (fromSide === 'right') {
      const minClear = Math.max(OBSTACLE_CLEARANCE, Math.abs(dx) * 0.35 + 16, Math.abs(dy) * 0.14 + 24);
      const baseApex = Math.max(p0.x, p3.x) + minClear;
      const apexX = Math.max(baseApex, archApex ?? baseApex) + parallelBow;
      p1 = { x: apexX, y: p0.y };
      p2 = { x: apexX, y: p3.y };
    } else if (fromSide === 'left') {
      const minClear = Math.max(OBSTACLE_CLEARANCE, Math.abs(dx) * 0.35 + 16, Math.abs(dy) * 0.14 + 24);
      const baseApex = Math.min(p0.x, p3.x) - minClear;
      const apexX = Math.min(baseApex, archApex ?? baseApex) - parallelBow;
      p1 = { x: apexX, y: p0.y };
      p2 = { x: apexX, y: p3.y };
    } else if (fromSide === 'top') {
      const minClear = Math.max(OBSTACLE_CLEARANCE, Math.abs(dy) * 0.35 + 16, Math.abs(dx) * 0.14 + 24);
      const baseApex = Math.min(p0.y, p3.y) - minClear;
      const apexY = Math.min(baseApex, archApex ?? baseApex) - parallelBow;
      p1 = { x: p0.x, y: apexY };
      p2 = { x: p3.x, y: apexY };
    } else {
      const minClear = Math.max(OBSTACLE_CLEARANCE, Math.abs(dy) * 0.35 + 16, Math.abs(dx) * 0.14 + 24);
      const baseApex = Math.max(p0.y, p3.y) + minClear;
      const apexY = Math.max(baseApex, archApex ?? baseApex) + parallelBow;
      p1 = { x: p0.x, y: apexY };
      p2 = { x: p3.x, y: apexY };
    }
    return { start: p0, control1: p1, control2: p2, end: p3 };
  }

  const fromHoriz = isHorizontalSide(fromSide);
  const toHoriz = isHorizontalSide(toSide);

  if (fromHoriz && toHoriz) {
    // Opposite horizontal: right -> left or left -> right
    const span = Math.abs(dx);
    const desired = Math.max(24, dist * 0.35);
    const handle = span > 1 ? Math.min(desired, span * 0.92) : Math.max(18, dist * 0.3);
    p1 = { x: p0.x + n0.x * handle, y: p0.y };
    p2 = { x: p3.x + n3.x * handle, y: p3.y };
  } else if (!fromHoriz && !toHoriz) {
    // Opposite vertical: bottom -> top or top -> bottom
    const span = Math.abs(dy);
    const desired = Math.max(24, dist * 0.35);
    const handle = span > 1 ? Math.min(desired, span * 0.92) : Math.max(18, dist * 0.3);
    p1 = { x: p0.x, y: p0.y + n0.y * handle };
    p2 = { x: p3.x, y: p3.y + n3.y * handle };
  } else {
    // Orthogonal L-bend: one horizontal side, one vertical side
    const hx = Math.abs(dx) > 1 ? Math.min(Math.max(16, Math.abs(dx) * 0.6), Math.abs(dx) * 0.95) : 24;
    const hy = Math.abs(dy) > 1 ? Math.min(Math.max(16, Math.abs(dy) * 0.6), Math.abs(dy) * 0.95) : 24;
    p1 = fromHoriz ? { x: p0.x + n0.x * hx, y: p0.y } : { x: p0.x, y: p0.y + n0.y * hy };
    p2 = toHoriz ? { x: p3.x + n3.x * hx, y: p3.y } : { x: p3.x, y: p3.y + n3.y * hy };
  }

  if (Math.abs(parallelBow) > 0.01 && dist > 1e-3) {
    const perpX = -dy / dist;
    const perpY = dx / dist;
    p1 = { x: p1.x + perpX * parallelBow, y: p1.y + perpY * parallelBow };
    p2 = { x: p2.x + perpX * parallelBow, y: p2.y + perpY * parallelBow };
  }

  return { start: p0, control1: p1, control2: p2, end: p3 };
}

function choosePrimaryFacingSides(
  fromRect: Rect,
  toRect: Rect,
  preferred?: CrossLinkPreferredSides,
): { fromSide: PortSide; toSide: PortSide; gapX: number; gapY: number } {
  const dx = rectMidX(toRect) - rectMidX(fromRect);
  const dy = rectMidY(toRect) - rectMidY(fromRect);
  const sepRight = toRect.left - fromRect.right;
  const sepLeft = fromRect.left - toRect.right;
  const gapX = Math.max(sepRight, sepLeft);
  const sepBottom = toRect.top - fromRect.bottom;
  const sepTop = fromRect.top - toRect.bottom;
  const gapY = Math.max(sepBottom, sepTop);

  let goRight = dx >= 0;
  if (
    preferred &&
    isHorizontalSide(preferred.fromSide) &&
    preferred.fromSide !== preferred.toSide &&
    Math.abs(dx) < CROSS_LINK_DIRECTION_HYSTERESIS
  ) {
    goRight = preferred.fromSide === 'right';
  }
  const horizFrom: PortSide = goRight ? 'right' : 'left';
  const horizTo: PortSide = goRight ? 'left' : 'right';

  let goDown = dy >= 0;
  if (
    preferred &&
    !isHorizontalSide(preferred.fromSide) &&
    preferred.fromSide !== preferred.toSide &&
    Math.abs(dy) < CROSS_LINK_DIRECTION_HYSTERESIS
  ) {
    goDown = preferred.fromSide === 'bottom';
  }
  const vertFrom: PortSide = goDown ? 'bottom' : 'top';
  const vertTo: PortSide = goDown ? 'top' : 'bottom';

  // Case 1: Vertically stacked (horizontally overlapping, vertically separated)
  if (gapY >= 0 && gapX < 0) {
    return { fromSide: vertFrom, toSide: vertTo, gapX, gapY };
  }

  // Case 2: Side-by-side (vertically overlapping, horizontally separated)
  if (gapX >= 0 && gapY < 0) {
    return { fromSide: horizFrom, toSide: horizTo, gapX, gapY };
  }

  // Case 3: Truly diagonal (separated in both axes)
  if (gapX >= 0 && gapY >= 0) {
    if (preferred) {
      const prefHoriz = isHorizontalSide(preferred.fromSide) && isHorizontalSide(preferred.toSide) && preferred.fromSide !== preferred.toSide;
      const prefVert = !isHorizontalSide(preferred.fromSide) && !isHorizontalSide(preferred.toSide) && preferred.fromSide !== preferred.toSide;
      if (prefHoriz && gapY <= gapX + CROSS_LINK_SIDE_HYSTERESIS) {
        return { fromSide: horizFrom, toSide: horizTo, gapX, gapY };
      }
      if (prefVert && gapX <= gapY + CROSS_LINK_SIDE_HYSTERESIS) {
        return { fromSide: vertFrom, toSide: vertTo, gapX, gapY };
      }
    }
    if (gapX >= gapY) {
      return { fromSide: horizFrom, toSide: horizTo, gapX, gapY };
    }
    return { fromSide: vertFrom, toSide: vertTo, gapX, gapY };
  }

  // Case 4: Overlapping boxes (e.g., mid-drag)
  if (preferred && preferred.fromSide !== preferred.toSide) {
    if (isHorizontalSide(preferred.fromSide) && isHorizontalSide(preferred.toSide)) {
      return { fromSide: horizFrom, toSide: horizTo, gapX, gapY };
    }
    if (!isHorizontalSide(preferred.fromSide) && !isHorizontalSide(preferred.toSide)) {
      return { fromSide: vertFrom, toSide: vertTo, gapX, gapY };
    }
  }
  const avgW = Math.max(1, (rectWidth(fromRect) + rectWidth(toRect)) / 2);
  const avgH = Math.max(1, (rectHeight(fromRect) + rectHeight(toRect)) / 2);
  if (Math.abs(dx) / avgW >= Math.abs(dy) / avgH) {
    return { fromSide: horizFrom, toSide: horizTo, gapX, gapY };
  }
  return { fromSide: vertFrom, toSide: vertTo, gapX, gapY };
}

interface PlannedLink {
  link: CrossLinkInput;
  fromRect: Rect;
  toRect: Rect;
  fromSide: PortSide;
  toSide: PortSide;
  archApex?: number;
  fromOffset: number;
  toOffset: number;
  parallelIndex: number;
  parallelCount: number;
}

/**
 * Pure, deterministic routing engine for all visible cross-links.
 * Guarantees curves leave/enter facing borders cleanly, never run through their own two nodes,
 * avoid intermediate obstacles when simple and stable, spread multiple ports on shared sides,
 * separate parallel connections, keep label pills legible, and report exact bounding boxes.
 */
export function computeCrossLinkRoutes(
  links: ReadonlyArray<CrossLinkInput>,
  nodeRects: ReadonlyMap<string, Rect>,
  options: ComputeCrossLinkRoutesOptions = {},
): CrossLinkRoute[] {
  const activeLinks = links.filter(
    (l) => l.fromId !== l.toId && nodeRects.has(l.fromId) && nodeRects.has(l.toId),
  );
  if (activeLinks.length === 0) return [];

  const avoidObstacles = options.avoidObstacles !== false;
  const grid = avoidObstacles ? new ObstacleGrid(nodeRects) : null;

  // Stage 1: Side selection + simple, stable obstacle avoidance
  const planned: PlannedLink[] = activeLinks.map((link) => {
    const fromRect = nodeRects.get(link.fromId)!;
    const toRect = nodeRects.get(link.toId)!;
    const preferred = options.preferredSides?.get(link.id);
    const primary = choosePrimaryFacingSides(fromRect, toRect, preferred);

    let chosenFrom = primary.fromSide;
    let chosenTo = primary.toSide;
    let chosenApex: number | undefined;

    if (grid && Math.hypot(rectMidX(toRect) - rectMidX(fromRect), rectMidY(toRect) - rectMidY(fromRect)) <= MAX_OBSTACLE_AVOIDANCE_DIST) {
      // While dragging with a preferred side, keep side choice smooth without obstacle-jumping
      if (preferred) {
        const prefCurve = buildCurve(
          sideAnchor(fromRect, preferred.fromSide),
          sideAnchor(toRect, preferred.toSide),
          preferred.fromSide,
          preferred.toSide,
        );
        const prefIsSameSide = preferred.fromSide === preferred.toSide;
        const primaryCurve = buildCurve(
          sideAnchor(fromRect, primary.fromSide),
          sideAnchor(toRect, primary.toSide),
          primary.fromSide,
          primary.toSide,
        );
        const primaryObs = grid.inspectCurveObstacles(primaryCurve, link.fromId, link.toId);
        if (
          prefIsSameSide &&
          primaryObs.count > 0 &&
          !curveEntersOwnNode(prefCurve, fromRect) &&
          !curveEntersOwnNode(prefCurve, toRect)
        ) {
          chosenFrom = preferred.fromSide;
          chosenTo = preferred.toSide;
          if (primaryObs.hitBounds) {
            if (chosenFrom === 'right') chosenApex = primaryObs.hitBounds.right + OBSTACLE_CLEARANCE;
            else if (chosenFrom === 'left') chosenApex = primaryObs.hitBounds.left - OBSTACLE_CLEARANCE;
            else if (chosenFrom === 'top') chosenApex = primaryObs.hitBounds.top - OBSTACLE_CLEARANCE;
            else chosenApex = primaryObs.hitBounds.bottom + OBSTACLE_CLEARANCE;
          }
        }
      } else {
        const primaryCurve = buildCurve(
          sideAnchor(fromRect, primary.fromSide),
          sideAnchor(toRect, primary.toSide),
          primary.fromSide,
          primary.toSide,
        );
        const primaryObs = grid.inspectCurveObstacles(primaryCurve, link.fromId, link.toId);

        if (primaryObs.count > 0 && primaryObs.hitBounds) {
          const directLen = approxCurveLength(primaryCurve);
          const maxDetourLen = directLen * 3.0 + 450;
          const obsBox = primaryObs.hitBounds;
          const dx = rectMidX(toRect) - rectMidX(fromRect);
          const dy = rectMidY(toRect) - rectMidY(fromRect);
          const hFrom: PortSide = dx >= 0 ? 'right' : 'left';
          const hTo: PortSide = dx >= 0 ? 'left' : 'right';
          const vFrom: PortSide = dy >= 0 ? 'bottom' : 'top';
          const vTo: PortSide = dy >= 0 ? 'top' : 'bottom';

          interface Candidate {
            fromSide: PortSide;
            toSide: PortSide;
            apex?: number;
            priority: number;
          }
          const candidates: Candidate[] = [];

          // For diagonal layouts, first try the alternative facing pairs (other opposite + L-bends)
          if (primary.gapX >= 0 && primary.gapY >= 0) {
            if (isHorizontalSide(primary.fromSide)) {
              candidates.push({ fromSide: vFrom, toSide: vTo, priority: 1 });
            } else {
              candidates.push({ fromSide: hFrom, toSide: hTo, priority: 1 });
            }
            candidates.push({ fromSide: hFrom, toSide: vTo, priority: 2 });
            candidates.push({ fromSide: vFrom, toSide: hTo, priority: 2 });
          }

          // Clean C-arches around blocking obstacles
          if (!isHorizontalSide(primary.fromSide)) {
            candidates.push({
              fromSide: 'right',
              toSide: 'right',
              apex: obsBox.right + OBSTACLE_CLEARANCE,
              priority: 3,
            });
            candidates.push({
              fromSide: 'left',
              toSide: 'left',
              apex: obsBox.left - OBSTACLE_CLEARANCE,
              priority: 3,
            });
          } else {
            candidates.push({
              fromSide: 'top',
              toSide: 'top',
              apex: obsBox.top - OBSTACLE_CLEARANCE,
              priority: 3,
            });
            candidates.push({
              fromSide: 'bottom',
              toSide: 'bottom',
              apex: obsBox.bottom + OBSTACLE_CLEARANCE,
              priority: 3,
            });
          }

          let bestHits = primaryObs.count;
          let bestScore = primaryObs.count * 100_000 + directLen;

          for (const cand of candidates) {
            const p0 = sideAnchor(fromRect, cand.fromSide);
            const p3 = sideAnchor(toRect, cand.toSide);
            const curve = buildCurve(p0, p3, cand.fromSide, cand.toSide, cand.apex);
            if (curveEntersOwnNode(curve, fromRect) || curveEntersOwnNode(curve, toRect)) {
              continue;
            }
            const len = approxCurveLength(curve);
            if (len > maxDetourLen) continue;
            const obs = grid.inspectCurveObstacles(curve, link.fromId, link.toId, bestHits + 1);
            if (obs.count >= primaryObs.count || obs.count > bestHits) continue;
            const score = obs.count * 100_000 + cand.priority * 40 + len;
            if (obs.count < bestHits || (obs.count === bestHits && score < bestScore)) {
              bestHits = obs.count;
              bestScore = score;
              chosenFrom = cand.fromSide;
              chosenTo = cand.toSide;
              chosenApex = cand.apex;
            }
          }
        }
      }
    }

    return {
      link,
      fromRect,
      toRect,
      fromSide: chosenFrom,
      toSide: chosenTo,
      archApex: chosenApex,
      fromOffset: 0,
      toOffset: 0,
      parallelIndex: 0,
      parallelCount: 1,
    };
  });

  // Stage 2a: Port spreading when multiple connections attach to the same side of the same node
  interface PortSlot {
    planIndex: number;
    end: CrossLinkEnd;
    sortCoord: number;
    linkId: string;
  }
  const portBuckets = new Map<string, PortSlot[]>();
  const addPortSlot = (
    nodeId: string,
    side: PortSide,
    planIndex: number,
    end: CrossLinkEnd,
    otherRect: Rect,
    linkId: string,
  ) => {
    const key = `${nodeId}|${side}`;
    let bucket = portBuckets.get(key);
    if (!bucket) {
      bucket = [];
      portBuckets.set(key, bucket);
    }
    const sortCoord = isHorizontalSide(side) ? rectMidY(otherRect) : rectMidX(otherRect);
    bucket.push({ planIndex, end, sortCoord, linkId });
  };

  for (let i = 0; i < planned.length; i++) {
    const p = planned[i]!;
    addPortSlot(p.link.fromId, p.fromSide, i, 'from', p.toRect, p.link.id);
    addPortSlot(p.link.toId, p.toSide, i, 'to', p.fromRect, p.link.id);
  }

  portBuckets.forEach((slots, key) => {
    if (slots.length <= 1) return;
    const sep = key.lastIndexOf('|');
    const nodeId = key.slice(0, sep);
    const side = key.slice(sep + 1) as PortSide;
    const rect = nodeRects.get(nodeId)!;
    slots.sort((a, b) => {
      if (Math.abs(a.sortCoord - b.sortCoord) > 0.5) return a.sortCoord - b.sortCoord;
      if (a.linkId !== b.linkId) return a.linkId < b.linkId ? -1 : 1;
      return a.end === b.end ? 0 : a.end === 'from' ? -1 : 1;
    });
    const sideLen = isHorizontalSide(side) ? rectHeight(rect) : rectWidth(rect);
    const inset = Math.min(PORT_CORNER_INSET_MAX, sideLen * PORT_CORNER_INSET_RATIO);
    const usable = Math.max(0, sideLen - 2 * inset);
    const step = Math.min(PORT_MAX_SPACING, usable / Math.max(1, slots.length - 1));
    const center = (slots.length - 1) / 2;
    for (let idx = 0; idx < slots.length; idx++) {
      const slot = slots[idx]!;
      const offset = (idx - center) * step;
      if (slot.end === 'from') planned[slot.planIndex]!.fromOffset = offset;
      else planned[slot.planIndex]!.toOffset = offset;
    }
  });

  // Stage 2b: Parallel separation when multiple links connect the exact same pair of nodes
  const pairBuckets = new Map<string, number[]>();
  for (let i = 0; i < planned.length; i++) {
    const { fromId, toId } = planned[i]!.link;
    const key = fromId < toId ? `${fromId}|${toId}` : `${toId}|${fromId}`;
    let bucket = pairBuckets.get(key);
    if (!bucket) {
      bucket = [];
      pairBuckets.set(key, bucket);
    }
    bucket.push(i);
  }

  pairBuckets.forEach((indices) => {
    if (indices.length <= 1) return;
    indices.sort((a, b) => {
      const idA = planned[a]!.link.id;
      const idB = planned[b]!.link.id;
      return idA < idB ? -1 : idA > idB ? 1 : 0;
    });
    const count = indices.length;
    for (let j = 0; j < count; j++) {
      const p = planned[indices[j]!]!;
      p.parallelIndex = j;
      p.parallelCount = count;
    }
  });

  // Stage 3 & 4: Build final curves, de-overlap labels, compute arrowheads & exact bounds
  const placedLabelRects: Rect[] = [];
  const routes: CrossLinkRoute[] = [];

  for (const p of planned) {
    const p0 = sideAnchor(p.fromRect, p.fromSide, p.fromOffset);
    const p3 = sideAnchor(p.toRect, p.toSide, p.toOffset);
    let parallelBow = 0;
    if (p.parallelCount > 1) {
      if (p.fromSide === p.toSide) {
        // Concentric arches for same-side parallel links
        parallelBow = p.parallelIndex * 26.0;
      } else {
        // Canonical sign independent of link direction so opposing parallel links separate cleanly
        const dirSign = p.link.fromId < p.link.toId ? 1 : -1;
        parallelBow = (p.parallelIndex - (p.parallelCount - 1) / 2) * PARALLEL_BOW_STEP * dirSign;
      }
    }

    const curve = buildCurve(p0, p3, p.fromSide, p.toSide, p.archApex, parallelBow);
    const midpoint = bezierPoint(curve, 0.5);
    const { arrowLeft, arrowRight } = computeArrowWings(curve);

    const trimmedLabel = (p.link.label ?? '').trim();
    let labelPoint = midpoint;
    let labelRect: Rect | null = null;

    if (trimmedLabel.length > 0) {
      const pillW = Math.max(36.0, trimmedLabel.length * 7.0 + 18.0);
      const pillHalfW = pillW / 2;
      const pillHalfH = LABEL_HEIGHT / 2;

      let bestPoint = midpoint;
      let bestRect: Rect = {
        left: midpoint.x - pillHalfW,
        top: midpoint.y - pillHalfH,
        right: midpoint.x + pillHalfW,
        bottom: midpoint.y + pillHalfH,
      };
      let bestPenalty = Infinity;

      const evaluateLabelCandidate = (pt: Point, extraPenalty: number) => {
        const candRect: Rect = {
          left: pt.x - pillHalfW,
          top: pt.y - pillHalfH,
          right: pt.x + pillHalfW,
          bottom: pt.y + pillHalfH,
        };
        const paddedCand = expandRect(candRect, LABEL_GAP);
        let penalty = extraPenalty;
        for (const existing of placedLabelRects) {
          if (rectsTouch(paddedCand, existing)) penalty += 100;
        }
        if (rectsTouch(paddedCand, p.fromRect)) penalty += 50;
        if (rectsTouch(paddedCand, p.toRect)) penalty += 50;
        if (grid) {
          penalty += grid.countRectObstacles(paddedCand, p.link.fromId, p.link.toId) * 20;
        }
        if (penalty < bestPenalty) {
          bestPenalty = penalty;
          bestPoint = pt;
          bestRect = candRect;
        }
        return penalty;
      };

      for (let ci = 0; ci < LABEL_CANDIDATE_TS.length; ci++) {
        const pt = bezierPoint(curve, LABEL_CANDIDATE_TS[ci]!);
        if (evaluateLabelCandidate(pt, 0) === 0) {
          break;
        }
      }

      if (bestPenalty > 0) {
        if (p.fromSide === p.toSide) {
          const n = outwardNormal(p.fromSide);
          evaluateLabelCandidate(
            {
              x: midpoint.x + n.x * (pillHalfW + 4),
              y: midpoint.y + n.y * (pillHalfH + 4),
            },
            1,
          );
        } else {
          const tan = bezierDerivative(curve, 0.5);
          const tanLen = Math.hypot(tan.x, tan.y);
          if (tanLen > 1e-4) {
            const nx = -tan.y / tanLen;
            const ny = tan.x / tanLen;
            for (const dir of [1, -1]) {
              evaluateLabelCandidate(
                {
                  x: midpoint.x + dir * nx * (pillHalfW + 4),
                  y: midpoint.y + dir * ny * (pillHalfH + 4),
                },
                1,
              );
            }
          }
        }
      }

      labelPoint = bestPoint;
      labelRect = bestRect;
      placedLabelRects.push(bestRect);
    }

    let bounds = expandRect(bezierExactBounds(curve), HANDLE_PAD);
    if (labelRect) {
      bounds = unionRect(bounds, expandRect(labelRect, 4.0));
    }

    routes.push({
      id: p.link.id,
      fromId: p.link.fromId,
      toId: p.link.toId,
      fromSide: p.fromSide,
      toSide: p.toSide,
      curve,
      midpoint,
      labelPoint,
      labelRect,
      arrowLeft,
      arrowRight,
      bounds,
    });
  }

  return routes;
}

/** Preview curve while creating a new cross-link or dragging one end of an existing cross-link. */
export function computeCrossLinkPreview(
  fixedRect: Rect,
  cursorPoint: Point,
  targetRect: Rect | null,
  draggingEnd: CrossLinkEnd = 'to',
): { curve: BezierCurveData; arrowLeft: Point; arrowRight: Point; bounds: Rect } {
  const effectiveTargetRect: Rect = targetRect ?? {
    left: cursorPoint.x,
    top: cursorPoint.y,
    right: cursorPoint.x,
    bottom: cursorPoint.y,
  };
  const fromRect = draggingEnd === 'to' ? fixedRect : effectiveTargetRect;
  const toRect = draggingEnd === 'to' ? effectiveTargetRect : fixedRect;
  const { fromSide, toSide } = choosePrimaryFacingSides(fromRect, toRect);
  const p0 = draggingEnd === 'from' && !targetRect ? cursorPoint : sideAnchor(fromRect, fromSide);
  const p3 = draggingEnd === 'to' && !targetRect ? cursorPoint : sideAnchor(toRect, toSide);
  const curve = buildCurve(p0, p3, fromSide, toSide);
  const { arrowLeft, arrowRight } = computeArrowWings(curve);
  return {
    curve,
    arrowLeft,
    arrowRight,
    bounds: expandRect(bezierExactBounds(curve), HANDLE_PAD),
  };
}

/** Shortest Euclidean distance from `point` to line segment `a -> b`. */
function distancePointToSegment(p: Point, a: Point, b: Point): number {
  const dx = b.x - a.x;
  const dy = b.y - a.y;
  const lenSq = dx * dx + dy * dy;
  if (lenSq < 1e-12) return Math.hypot(p.x - a.x, p.y - a.y);
  const t = Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq));
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
}

/** Shortest distance from a world-space point to a cubic Bézier curve (24-segment piecewise linear). */
export function distancePointToBezier(point: Point, curve: BezierCurveData, segments = 24): number {
  let best = Infinity;
  let prev = curve.start;
  for (let i = 1; i <= segments; i++) {
    const next = bezierPoint(curve, i / segments);
    const d = distancePointToSegment(point, prev, next);
    if (d < best) best = d;
    prev = next;
  }
  return best;
}

/**
 * Hit-tests all visible cross-link routes at a world-space point.
 * Pass `tolerance = CROSS_LINK_HIT_TOLERANCE_PT / zoom` so the hit width stays 8 pt to both sides
 * regardless of zoom level. Returns the closest matching route id, or null.
 */
export function hitTestCrossLinks(
  point: Point,
  routes: ReadonlyArray<CrossLinkRoute>,
  worldTolerance: number,
): string | null {
  let bestId: string | null = null;
  let bestDist = worldTolerance;

  // Iterate in reverse drawing order so visually uppermost links win ties
  for (let i = routes.length - 1; i >= 0; i--) {
    const route = routes[i]!;
    if (!pointInRect(point, expandRect(route.bounds, worldTolerance))) continue;

    if (route.labelRect && pointInRect(point, expandRect(route.labelRect, worldTolerance * 0.5))) {
      return route.id;
    }

    const d = distancePointToBezier(point, route.curve);
    if (d <= bestDist) {
      bestDist = d;
      bestId = route.id;
    }
  }

  return bestId;
}

/** Hit-tests the start ('from') and end ('to') handles of a selected cross-link route. */
export function hitTestCrossLinkHandle(
  point: Point,
  route: CrossLinkRoute,
  worldRadius: number,
): CrossLinkEnd | null {
  const dTo = Math.hypot(point.x - route.curve.end.x, point.y - route.curve.end.y);
  const dFrom = Math.hypot(point.x - route.curve.start.x, point.y - route.curve.start.y);
  if (dTo <= worldRadius && dTo <= dFrom) return 'to';
  if (dFrom <= worldRadius) return 'from';
  return null;
}

/** Validates whether reconnecting one end of `linkId` to `targetNodeId` is allowed. */
export function validateCrossLinkReconnect(
  doc: Pick<MindmapDocument, 'nodes' | 'crossLinks'>,
  linkId: string,
  end: CrossLinkEnd,
  targetNodeId: string,
): CrossLinkReconnectValidation {
  const link: CrossLink | undefined = doc.crossLinks.find((l) => l.id === linkId);
  if (!link || !doc.nodes[targetNodeId]) {
    return { ok: false, reason: 'missing', message: 'Verbindung oder Zielknoten nicht gefunden.' };
  }
  const nextFromId = end === 'from' ? targetNodeId : link.fromId;
  const nextToId = end === 'to' ? targetNodeId : link.toId;

  if (nextFromId === link.fromId && nextToId === link.toId) {
    return { ok: true, unchanged: true };
  }
  if (nextFromId === nextToId) {
    return {
      ok: false,
      reason: 'same-node',
      message: 'Ein Knoten kann nicht mit sich selbst verbunden werden.',
    };
  }
  const duplicate = doc.crossLinks.some(
    (other) =>
      other.id !== linkId &&
      ((other.fromId === nextFromId && other.toId === nextToId) ||
        (other.fromId === nextToId && other.toId === nextFromId)),
  );
  if (duplicate) {
    return {
      ok: false,
      reason: 'duplicate',
      message: 'Zwischen diesen Knoten besteht schon eine Querverbindung.',
    };
  }
  return { ok: true };
}
