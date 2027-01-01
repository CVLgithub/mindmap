import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { addChild, createMindmap, getVisibleNodeIds, type MindmapDocument } from '@mindmap/core';
import {
  anchorOf,
  cameraAfterScroll,
  cameraAt,
  clampManualZoom,
  computeFitCamera,
  revealNode,
  stepZoomIn,
  stepZoomOut,
  waitForNodeFonts,
  wheelPixels,
  wheelZoomFactor,
  type CameraState,
} from '../camera';

const DESKTOP = {
  viewport: { width: 1280, height: 800 },
  insets: { left: 312, right: 48, top: 84, bottom: 48 },
};
const IPHONE = {
  viewport: { width: 375, height: 812 },
  insets: { left: 20, right: 20, top: 76, bottom: 96 },
};

function buildMap(branches: number, leaves: number): MindmapDocument {
  let doc = createMindmap({ id: 'test', title: 'Testmap' });
  for (let b = 0; b < branches; b++) {
    doc = addChild(doc, doc.rootId, `Ast ${b}`, { id: `b${b}` }).doc;
    for (let l = 0; l < leaves; l++) {
      doc = addChild(doc, `b${b}`, `Blatt ${b}.${l}`, { id: `b${b}l${l}` }).doc;
    }
  }
  return doc;
}

function onScreen(doc: MindmapDocument, id: string, cam: CameraState) {
  const { position } = doc.nodes[id]!;
  return { x: position.x * cam.zoom + cam.tx, y: position.y * cam.zoom + cam.ty };
}

describe('computeFitCamera', () => {
  it('keeps every visible node inside the free area on desktop', () => {
    const doc = buildMap(6, 4);
    const visibleIds = getVisibleNodeIds(doc);
    const cam = computeFitCamera({ doc, visibleIds, ...DESKTOP });
    for (const id of visibleIds) {
      const { size } = doc.nodes[id]!;
      const p = onScreen(doc, id, cam);
      expect(p.x - (size.width * cam.zoom) / 2).toBeGreaterThanOrEqual(DESKTOP.insets.left - 0.01);
      expect(p.x + (size.width * cam.zoom) / 2).toBeLessThanOrEqual(1280 - DESKTOP.insets.right + 0.01);
      expect(p.y - (size.height * cam.zoom) / 2).toBeGreaterThanOrEqual(DESKTOP.insets.top - 0.01);
      expect(p.y + (size.height * cam.zoom) / 2).toBeLessThanOrEqual(800 - DESKTOP.insets.bottom + 0.01);
    }
  });

  it('never enlarges small maps and allows Fit down to 10 % for huge maps (D-02)', () => {
    const small = buildMap(1, 0);
    const huge = buildMap(8, 40);
    expect(computeFitCamera({ doc: small, visibleIds: getVisibleNodeIds(small), ...DESKTOP }).zoom).toBe(1);
    const hugeCam = computeFitCamera({ doc: huge, visibleIds: getVisibleNodeIds(huge), ...DESKTOP });
    expect(hugeCam.zoom).toBeGreaterThanOrEqual(0.1);
    expect(hugeCam.zoom).toBeLessThan(0.25);
  });

  it('never starts below 60 % on first desktop open and centers root instead (D-02)', () => {
    const huge = buildMap(8, 40);
    const cam = computeFitCamera({
      doc: huge,
      visibleIds: getVisibleNodeIds(huge),
      ...DESKTOP,
      mode: 'initial',
    });
    expect(cam.zoom).toBe(0.6);
    const rootOnScreen = onScreen(huge, huge.rootId, cam);
    const availW = DESKTOP.viewport.width - DESKTOP.insets.left - DESKTOP.insets.right;
    const availH = DESKTOP.viewport.height - DESKTOP.insets.top - DESKTOP.insets.bottom;
    expect(rootOnScreen.x).toBeCloseTo(DESKTOP.insets.left + availW / 2);
    expect(rootOnScreen.y).toBeCloseTo(DESKTOP.insets.top + availH / 2);
  });

  it('steps cleanly from below 25 % on manual zoom (D-02)', () => {
    expect(stepZoomIn(0.1)).toBe(0.25);
    expect(stepZoomIn(0.24)).toBe(0.25);
    expect(stepZoomIn(0.25)).toBe(0.5);
    expect(stepZoomOut(0.15)).toBe(0.15);
    expect(stepZoomOut(0.25)).toBe(0.25);
    expect(stepZoomOut(0.5)).toBe(0.25);
    expect(clampManualZoom(0.15, 0.12)).toBe(0.15);
    expect(clampManualZoom(0.15, 0.2)).toBe(0.2);
    expect(clampManualZoom(0.5, 0.18)).toBe(0.25);
  });

  it('shows the root and the right main branches on the first iPhone view', () => {
    const doc = buildMap(4, 0);
    const root = doc.nodes[doc.rootId]!;
    const branches = Object.values(doc.nodes).filter(
      (n) => n.parentId === doc.rootId && n.side === 'right',
    );
    const first = (rootWidth: number, branchWidth: number) => {
      root.size.width = rootWidth;
      for (const branch of branches) {
        branch.size.width = branchWidth;
        branch.position.x = root.position.x + rootWidth / 2 + 72 + branchWidth / 2;
      }
      return computeFitCamera({ doc, visibleIds: getVisibleNodeIds(doc), ...IPHONE, readable: true });
    };
    const left = (cam: CameraState) =>
      onScreen(doc, doc.rootId, cam).x - (root.size.width * cam.zoom) / 2;

    const fits = first(200, 150);
    expect(fits.zoom).toBeCloseTo(335 / (200 + 72 + 150));
    expect(left(fits)).toBeCloseTo(20);
    const branch = branches[0]!;
    expect(onScreen(doc, branch.id, fits).x + (150 * fits.zoom) / 2).toBeCloseTo(355);
    expect(onScreen(doc, doc.rootId, fits).y).toBeCloseTo(396);

    const wide = first(320, 300);
    expect(wide.zoom).toBe(0.6);
    expect(left(wide)).toBeCloseTo(20);
    expect(first(80, 60).zoom).toBe(1);

    // Branches far apart: smaller while that is readable, otherwise only the width counts
    branch.position.y = root.position.y - 400;
    expect(first(80, 60).zoom).toBeCloseTo(640 / (2 * (400 + branch.size.height / 2)));
    branch.position.y = root.position.y - 900;
    expect(first(80, 60).zoom).toBe(1);
  });

  it('centers a map without branches on the first iPhone view', () => {
    const doc = createMindmap({ id: 'test', title: 'Leer' });
    const cam = computeFitCamera({ doc, visibleIds: [doc.rootId], ...IPHONE, readable: true });
    expect(cam.zoom).toBe(1);
    expect(onScreen(doc, doc.rootId, cam)).toEqual({ x: 187.5, y: 396 });
  });

  it('centers a visible target node and ignores a hidden one', () => {
    const doc = buildMap(8, 6);
    const visibleIds = getVisibleNodeIds(doc);
    const base = { doc, ...IPHONE, readable: true };
    const p = onScreen(doc, 'b7l5', computeFitCamera({ ...base, visibleIds, focusNodeId: 'b7l5' }));
    expect(p.x).toBeCloseTo(187.5);
    expect(p.y).toBeCloseTo(396);
    const large = buildMap(8, 40);
    const all = { doc: large, visibleIds: getVisibleNodeIds(large), ...DESKTOP };
    expect(computeFitCamera({ ...all, focusNodeId: 'b7l5' }).zoom).toBe(0.75);

    const withoutTarget = visibleIds.filter((id) => id !== 'b7l5');
    expect(
      computeFitCamera({ ...base, visibleIds: withoutTarget, focusNodeId: 'b7l5' }),
    ).toEqual(computeFitCamera({ ...base, visibleIds: withoutTarget }));
  });
});

describe('camera of a map that was left', () => {
  const doc = buildMap(4, 3);
  const ids = getVisibleNodeIds(doc);
  const view = { width: 375, height: 812 };
  const camera = { tx: -140, ty: 90, zoom: 0.85 };

  it('comes back to the same place', () => {
    const back = cameraAt(anchorOf(camera, doc, ids, view)!, doc, ids, view)!;
    expect(back.tx).toBeCloseTo(camera.tx);
    expect(back.ty).toBeCloseTo(camera.ty);
    expect(back.zoom).toBe(0.85);
  });

  it('follows its node to a new position and keeps the middle in another window', () => {
    const anchor = anchorOf(camera, doc, ids, view)!;
    const moved = structuredClone(doc);
    moved.nodes[anchor.nodeId]!.position.y += 300;
    const wide = { width: 812, height: 375 };
    const p = onScreen(moved, anchor.nodeId, cameraAt(anchor, moved, ids, wide)!);
    expect(p.x).toBeCloseTo(406 + anchor.dx);
    expect(p.y).toBeCloseTo(187.5 + anchor.dy);
  });

  it('is not used when its node is gone or hidden', () => {
    const anchor = anchorOf(camera, doc, ids, view)!;
    expect(cameraAt(anchor, doc, ids.filter((id) => id !== anchor.nodeId), view)).toBeNull();
  });
});

describe('mouse wheel', () => {
  it('converts lines and pages to pixels', () => {
    expect(wheelPixels({ deltaX: 0, deltaY: 100, deltaMode: 0 }, 800)).toEqual({ x: 0, y: 100 });
    expect(wheelPixels({ deltaX: 1, deltaY: -3, deltaMode: 1 }, 800)).toEqual({ x: 16, y: -48 });
    expect(wheelPixels({ deltaX: 0, deltaY: 1, deltaMode: 2 }, 800)).toEqual({ x: 0, y: 800 });
  });

  it('zooms about a fifth per notch, and back to where it was', () => {
    expect(wheelZoomFactor(-120)).toBeCloseTo(1.22, 2);
    expect(wheelZoomFactor(-120) * wheelZoomFactor(120)).toBeCloseTo(1);
    expect(wheelZoomFactor(-2)).toBeCloseTo(1.016, 3); // pinch on a trackpad
  });
});

describe('waitForNodeFonts', () => {
  let onReady: ReturnType<typeof vi.fn<() => void>>;
  let settleFont: { resolve: () => void; reject: () => void };

  beforeEach(() => {
    vi.useFakeTimers();
    onReady = vi.fn<() => void>();
    vi.stubGlobal('requestAnimationFrame', (cb: () => void) => setTimeout(cb, 16));
    vi.stubGlobal('document', {
      fonts: {
        load: () =>
          new Promise<void>((resolve, reject) => {
            settleFont = { resolve, reject };
          }),
        ready: Promise.resolve(),
      },
    });
  });
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.useRealTimers();
  });

  it('continues once as soon as fonts are ready', async () => {
    waitForNodeFonts({ maxWaitMs: 400, onReady });
    await vi.advanceTimersByTimeAsync(50);
    expect(onReady).not.toHaveBeenCalled();
    settleFont.resolve();
    await vi.advanceTimersByTimeAsync(16);
    expect(onReady).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(1000);
    expect(onReady).toHaveBeenCalledTimes(1);
  });

  it('continues at the limit and ignores fonts arriving later', async () => {
    waitForNodeFonts({ maxWaitMs: 400, onReady });
    await vi.advanceTimersByTimeAsync(400);
    expect(onReady).toHaveBeenCalledTimes(1);
    settleFont.resolve();
    await vi.advanceTimersByTimeAsync(1000);
    expect(onReady).toHaveBeenCalledTimes(1);
  });

  it('continues when a font fails to load', async () => {
    waitForNodeFonts({ maxWaitMs: 400, onReady });
    settleFont.reject();
    await vi.advanceTimersByTimeAsync(0);
    expect(onReady).toHaveBeenCalledTimes(1);
  });

  it('does nothing after being cancelled', async () => {
    const cancel = waitForNodeFonts({ maxWaitMs: 400, onReady });
    cancel();
    settleFont.resolve();
    await vi.advanceTimersByTimeAsync(1000);
    expect(onReady).not.toHaveBeenCalled();
  });
});

describe('cameraAfterScroll', () => {
  const area = { left: 20, top: 76, right: 355, bottom: 360 };
  const node = (y: number, height = 40) => ({ position: { x: 0, y }, size: { width: 100, height } });
  const camera: CameraState = { tx: 180, ty: 200, zoom: 1 };
  const scroll = { left: 0, top: 30 };

  it('takes over what the browser has scrolled while nothing moves', () => {
    expect(cameraAfterScroll(camera, false, scroll, undefined, area)).toEqual({ tx: 180, ty: 170, zoom: 1 });
    expect(cameraAfterScroll(camera, false, scroll, node(0), area)).toEqual({ tx: 180, ty: 170, zoom: 1 });
    // Too tall to be shown as a whole, the browser knows where the cursor is
    expect(cameraAfterScroll(camera, false, scroll, node(0, 900), area)).toEqual({ tx: 180, ty: 170, zoom: 1 });
  });

  it('stays at the goal while moving there, the way does not count twice (F8-06)', () => {
    expect(cameraAfterScroll(camera, true, scroll, node(0), area)).toBe(camera);
    expect(cameraAfterScroll(camera, true, scroll, node(0, 900), area)).toBe(camera);
    expect(cameraAfterScroll(camera, true, scroll, undefined, area)).toBe(camera);
  });

  it('never leaves the edited node outside', () => {
    for (const isMoving of [true, false]) {
      expect(cameraAfterScroll(camera, isMoving, scroll, node(900), area)).toBeNull();
      expect(cameraAfterScroll(camera, isMoving, scroll, node(-900), area)).toBeNull();
    }
  });
});

describe('revealNode', () => {
  const area = { left: 20, top: 76, right: 355, bottom: 360 };
  const node = (x: number, y: number, width = 100, height = 40) => ({
    position: { x, y },
    size: { width, height },
  });
  const camera: CameraState = { tx: 180, ty: 200, zoom: 1 };

  it('does nothing if the node is already visible', () => {
    expect(revealNode(camera, node(0, 0), area)).toBe(camera);
  });

  it('moves only the axis that is needed, and only as far as needed', () => {
    expect(revealNode(camera, node(0, 300), area)).toEqual({ tx: 180, ty: 40, zoom: 1 });
    expect(revealNode(camera, node(-200, 0), area)).toEqual({ tx: 270, ty: 200, zoom: 1 });
  });

  it('raises a small zoom around the node', () => {
    const small: CameraState = { tx: 180, ty: 200, zoom: 0.5 };
    const next = revealNode(small, node(40, 20), area, { minZoom: 1 });
    expect(next).toEqual({ tx: 160, ty: 190, zoom: 1 });
    expect(40 * next.zoom + next.tx).toBe(40 * small.zoom + small.tx);
  });

  it('shows the start of a node that does not fit, or its end while typing there', () => {
    const tall = node(0, 0, 100, 400);
    expect(revealNode(camera, tall, area).ty).toBe(276);
    expect(revealNode(camera, tall, area, { showEnd: true }).ty).toBe(160);
  });
});
