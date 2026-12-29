import {
  getAllTaskProgress,
  getHiddenDescendantCount,
  getVisibleNodeIds,
  type MindmapDocument,
  type MindmapNode,
  type NodeColorId,
} from '@mindmap/core';
import { computeEffectiveColors, computeNodeDepths } from './format';

interface ExportPalette {
  canvas: string;
  dot: string;
  rootBg: string;
  rootText: string;
  nodeBg: string;
  nodeBorder: string;
  nodeText: string;
  nodeTextDone: string;
  link: string;
  linkLabelBg: string;
  linkLabelText: string;
  pillBg: string;
  pillText: string;
  success: string;
  successSoft: string;
  successText: string;
  checkMark: string;
  controlBorder: string;
  branches: Record<NodeColorId, { fill: string; border: string; text: string; line: string }>;
}

function readCssVar(name: string, fallback: string): string {
  if (typeof document === 'undefined') return fallback;
  const val = getComputedStyle(document.documentElement).getPropertyValue(name).trim();
  return val || fallback;
}

function readBranchPalette(colorId: NodeColorId): {
  fill: string;
  border: string;
  text: string;
  line: string;
} {
  const probe = document.createElement('div');
  probe.className = `mm-color-${colorId}`;
  probe.style.position = 'fixed';
  probe.style.visibility = 'hidden';
  probe.style.pointerEvents = 'none';
  document.body.appendChild(probe);
  const cs = getComputedStyle(probe);
  const res = {
    fill: cs.getPropertyValue('--mm-branch-fill').trim() || '#eff0f2',
    border: cs.getPropertyValue('--mm-branch-border').trim() || '#bdc1c7',
    text: cs.getPropertyValue('--mm-branch-text').trim() || '#525d6b',
    line: cs.getPropertyValue('--mm-branch-line').trim() || '#78818c',
  };
  document.body.removeChild(probe);
  return res;
}

function getExportPalette(): ExportPalette {
  return {
    canvas: readCssVar('--mm-canvas', '#f3f3f6'),
    dot: readCssVar('--mm-canvas-dot', 'rgba(17, 17, 20, 0.10)'),
    rootBg: readCssVar('--mm-node-root-bg', '#1c1c1e'),
    rootText: readCssVar('--mm-node-root-text', '#ffffff'),
    nodeBg: readCssVar('--mm-node-bg', '#ffffff'),
    nodeBorder: readCssVar('--mm-node-border', 'rgba(17, 17, 20, 0.10)'),
    nodeText: readCssVar('--mm-node-text', '#1c1c1e'),
    nodeTextDone: readCssVar('--mm-node-text-done', '#6e6e76'),
    link: readCssVar('--mm-link', '#6e6e76'),
    linkLabelBg: readCssVar('--mm-link-label-bg', '#ffffff'),
    linkLabelText: readCssVar('--mm-link-label-text', '#4f4f56'),
    pillBg: readCssVar('--mm-pill', '#ececf0'),
    pillText: readCssVar('--mm-text-secondary', '#62626a'),
    success: readCssVar('--mm-success', '#16803f'),
    successSoft: readCssVar('--mm-success-soft', 'rgba(22, 128, 63, 0.12)'),
    successText: readCssVar('--mm-success-text', '#15703a'),
    checkMark: readCssVar('--mm-check-mark', '#ffffff'),
    controlBorder: readCssVar('--mm-border-control', '#8a8a92'),
    branches: {
      blue: readBranchPalette('blue'),
      teal: readBranchPalette('teal'),
      green: readBranchPalette('green'),
      amber: readBranchPalette('amber'),
      orange: readBranchPalette('orange'),
      red: readBranchPalette('red'),
      purple: readBranchPalette('purple'),
      slate: readBranchPalette('slate'),
    },
  };
}

function drawRoundedRect(
  ctx: CanvasRenderingContext2D,
  x: number,
  y: number,
  w: number,
  h: number,
  r: number,
): void {
  const radius = Math.min(r, w / 2, h / 2);
  ctx.beginPath();
  ctx.moveTo(x + radius, y);
  ctx.lineTo(x + w - radius, y);
  ctx.quadraticCurveTo(x + w, y, x + w, y + radius);
  ctx.lineTo(x + w, y + h - radius);
  ctx.quadraticCurveTo(x + w, y + h, x + w - radius, y + h);
  ctx.lineTo(x + radius, y + h);
  ctx.quadraticCurveTo(x, y + h, x, y + h - radius);
  ctx.lineTo(x, y + radius);
  ctx.quadraticCurveTo(x, y, x + radius, y);
  ctx.closePath();
}

function wrapLines(
  ctx: CanvasRenderingContext2D,
  text: string,
  maxWidth: number,
): string[] {
  const raw = text || 'Neuer Knoten';
  const paragraphs = raw.split('\n');
  const lines: string[] = [];

  for (const para of paragraphs) {
    if (para.trim().length === 0) {
      lines.push('');
      continue;
    }
    const words = para.split(/\s+/);
    let current = '';
    for (const word of words) {
      const candidate = current ? `${current} ${word}` : word;
      if (ctx.measureText(candidate).width <= maxWidth || !current) {
        current = candidate;
      } else {
        lines.push(current);
        current = word;
      }
    }
    if (current) lines.push(current);
  }
  return lines.length > 0 ? lines : [' '];
}

/**
 * Renders the complete visible mindmap cleanly onto an offscreen 2x Canvas (100% local, Safari 15 safe).
 */
export function renderMindmapToCanvas(doc: MindmapDocument): HTMLCanvasElement {
  const palette = getExportPalette();
  const visibleIds = getVisibleNodeIds(doc);
  const visibleSet = new Set(visibleIds);
  const effectiveColors = computeEffectiveColors(doc);
  const depths = computeNodeDepths(doc);
  const progressMap = getAllTaskProgress(doc);

  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;

  for (const id of visibleIds) {
    const n = doc.nodes[id];
    if (!n) continue;
    const hw = n.size.width / 2;
    const hh = n.size.height / 2;
    if (n.position.x - hw < minX) minX = n.position.x - hw;
    if (n.position.y - hh < minY) minY = n.position.y - hh;
    if (n.position.x + hw > maxX) maxX = n.position.x + hw;
    if (n.position.y + hh > maxY) maxY = n.position.y + hh;
  }

  if (!Number.isFinite(minX)) {
    minX = -140;
    maxX = 140;
    minY = -60;
    maxY = 60;
  }

  // Account for cross-link arches above/below nodes
  const padX = 88;
  const padY = doc.crossLinks.length > 0 ? 128 : 88;
  const worldW = Math.max(360, maxX - minX + padX * 2);
  const worldH = Math.max(240, maxY - minY + padY * 2);

  // Keep within Safari's safe canvas dimensions while rendering crisp 2x
  const maxDim = Math.max(worldW, worldH);
  const scale = Math.min(2, Math.max(1, 3600 / maxDim));

  const canvas = document.createElement('canvas');
  canvas.width = Math.round(worldW * scale);
  canvas.height = Math.round(worldH * scale);

  const ctx = canvas.getContext('2d');
  if (!ctx) {
    throw new Error('Canvas 2D-Kontext nicht verfügbar.');
  }

  ctx.scale(scale, scale);

  // Background
  ctx.fillStyle = palette.canvas;
  ctx.fillRect(0, 0, worldW, worldH);

  // Calm 24px dot grid
  ctx.fillStyle = palette.dot;
  for (let gx = 12; gx < worldW; gx += 24) {
    for (let gy = 12; gy < worldH; gy += 24) {
      ctx.beginPath();
      ctx.arc(gx, gy, 1.1, 0, Math.PI * 2);
      ctx.fill();
    }
  }

  const offsetX = -minX + padX;
  const offsetY = -minY + padY;
  ctx.save();
  ctx.translate(offsetX, offsetY);

  // 1. Branch edges
  ctx.lineCap = 'round';
  for (const id of visibleIds) {
    const node = doc.nodes[id];
    if (!node || !node.parentId || !visibleSet.has(node.parentId)) continue;
    const parent = doc.nodes[node.parentId];
    if (!parent) continue;

    const depth = depths.get(id) ?? 1;
    const relX = node.position.x - parent.position.x;
    const relY = node.position.y - parent.position.y;
    const horizOverlap =
      Math.abs(relX) < (parent.size.width + node.size.width) * 0.42;
    const vertSeparated =
      Math.abs(relY) > (parent.size.height + node.size.height) * 0.55;

    const colorId = effectiveColors.get(id) ?? 'slate';
    const branch = palette.branches[colorId];

    ctx.beginPath();
    if (horizOverlap && vertSeparated) {
      const isAbove = relY < 0;
      const p0x = parent.position.x;
      const p0y =
        parent.position.y + (isAbove ? -parent.size.height / 2 : parent.size.height / 2);
      const p3x = node.position.x;
      const p3y =
        node.position.y + (isAbove ? node.size.height / 2 : -node.size.height / 2);
      const vdy = p3y - p0y;
      ctx.moveTo(p0x, p0y);
      ctx.bezierCurveTo(p0x, p0y + 0.5 * vdy, p3x, p3y - 0.5 * vdy, p3x, p3y);
    } else {
      const isLeft = Math.abs(relX) > 1 ? relX < 0 : node.side === 'left';
      const p0x = parent.position.x + (isLeft ? -parent.size.width / 2 : parent.size.width / 2);
      const p0y = parent.position.y;
      const p3x = node.position.x + (isLeft ? node.size.width / 2 : -node.size.width / 2);
      const p3y = node.position.y;
      const dx = p3x - p0x;
      ctx.moveTo(p0x, p0y);
      ctx.bezierCurveTo(p0x + 0.5 * dx, p0y, p3x - 0.5 * dx, p3y, p3x, p3y);
    }
    ctx.strokeStyle = branch.line;
    ctx.lineWidth = depth === 1 ? 3 : depth === 2 ? 2 : 1.5;
    ctx.stroke();
  }

  // 2. Cross-links (top/bottom arch)
  const rootNode: MindmapNode | null = doc.nodes[doc.rootId] ?? null;
  const rootX = rootNode ? rootNode.position.x : 0;
  const rootY = rootNode ? rootNode.position.y : 0;
  const rootTop = rootNode ? rootNode.position.y - rootNode.size.height / 2 : -28;
  const rootBottom = rootNode ? rootNode.position.y + rootNode.size.height / 2 : 28;

  for (const link of doc.crossLinks) {
    if (!visibleSet.has(link.fromId) || !visibleSet.has(link.toId)) continue;
    const from = doc.nodes[link.fromId]!;
    const to = doc.nodes[link.toId]!;
    const archDown = from.position.y > rootY + 32 && to.position.y > rootY + 32;
    const p0x = from.position.x;
    const p0y = archDown ? from.position.y + from.size.height / 2 : from.position.y - from.size.height / 2;
    const p3x = to.position.x;
    const p3y = archDown ? to.position.y + to.size.height / 2 : to.position.y - to.size.height / 2;
    const dist = Math.hypot(p3x - p0x, p3y - p0y);
    const arch = Math.max(64, dist * 0.22);
    const crossesRootX = (p0x <= rootX && p3x >= rootX) || (p3x <= rootX && p0x >= rootX);
    const ctrlY = archDown
      ? (crossesRootX ? Math.max(p0y, p3y, rootBottom) : Math.max(p0y, p3y)) + arch
      : (crossesRootX ? Math.min(p0y, p3y, rootTop) : Math.min(p0y, p3y)) - arch;

    ctx.save();
    ctx.setLineDash([6, 4]);
    ctx.strokeStyle = palette.link;
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    ctx.moveTo(p0x, p0y);
    ctx.bezierCurveTo(p0x, ctrlY, p3x, ctrlY, p3x, p3y);
    ctx.stroke();
    ctx.restore();

    // Arrowhead
    const uy = p3y - ctrlY >= 0 ? 1 : -1;
    ctx.strokeStyle = palette.link;
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    ctx.moveTo(p3x - 4.2, p3y - uy * 8);
    ctx.lineTo(p3x, p3y);
    ctx.lineTo(p3x + 4.2, p3y - uy * 8);
    ctx.stroke();

    if (link.label) {
      const midX = (p0x + p3x) / 2;
      const midY = 0.125 * (p0y + p3y) + 0.75 * ctrlY;
      ctx.font = '500 12px Inter, system-ui, sans-serif';
      const labelW = ctx.measureText(link.label).width + 16;
      const labelH = 22;
      drawRoundedRect(ctx, midX - labelW / 2, midY - labelH / 2, labelW, labelH, 11);
      ctx.fillStyle = palette.linkLabelBg;
      ctx.fill();
      ctx.strokeStyle = palette.nodeBorder;
      ctx.lineWidth = 1;
      ctx.stroke();
      ctx.fillStyle = palette.linkLabelText;
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText(link.label, midX, midY);
    }
  }

  // 3. Nodes
  for (const id of visibleIds) {
    const node = doc.nodes[id];
    if (!node) continue;
    const depth = depths.get(id) ?? 0;
    const colorId = effectiveColors.get(id) ?? 'slate';
    const branch = palette.branches[colorId];
    const progress = progressMap.get(id) ?? { done: 0, total: 0 };

    const x = node.position.x - node.size.width / 2;
    const y = node.position.y - node.size.height / 2;
    const w = node.size.width;
    const h = node.size.height;
    const radius = depth === 0 ? 18 : depth === 1 ? 14 : 10;

    drawRoundedRect(ctx, x, y, w, h, radius);
    if (depth === 0) {
      ctx.fillStyle = palette.rootBg;
      ctx.fill();
    } else if (depth === 1) {
      ctx.fillStyle = branch.fill;
      ctx.fill();
      ctx.strokeStyle = branch.border;
      ctx.lineWidth = 1.5;
      ctx.stroke();
    } else {
      ctx.fillStyle = palette.nodeBg;
      ctx.fill();
      ctx.strokeStyle = palette.nodeBorder;
      ctx.lineWidth = 1;
      ctx.stroke();
      if (node.color !== null) {
        ctx.fillStyle = branch.line;
        drawRoundedRect(ctx, x, y + 1, 3, h - 2, 2);
        ctx.fill();
      }
    }

    const padX = depth === 0 ? 20 : depth === 1 ? 16 : 12;
    let cursorX = x + padX;

    // Checkbox
    if (node.task !== null) {
      const boxY = node.position.y - 9;
      drawRoundedRect(ctx, cursorX, boxY, 18, 18, 5);
      if (node.task.checked) {
        ctx.fillStyle = palette.success;
        ctx.fill();
        ctx.strokeStyle = palette.checkMark;
        ctx.lineWidth = 2;
        ctx.beginPath();
        ctx.moveTo(cursorX + 4, boxY + 9.2);
        ctx.lineTo(cursorX + 7.5, boxY + 12.8);
        ctx.lineTo(cursorX + 14, boxY + 5.8);
        ctx.stroke();
      } else {
        ctx.strokeStyle = palette.controlBorder;
        ctx.lineWidth = 1.5;
        ctx.stroke();
      }
      cursorX += 26;
    }

    const progressReserve = progress.total > 0 ? 48 : 0;
    const textMaxW = Math.max(40, w - (cursorX - x) - padX - progressReserve);

    const fontSize = depth === 0 ? 21 : depth === 1 ? 17 : 16;
    const lineHeight = depth === 0 ? 28 : 22;
    const weight = depth === 0 ? '600' : depth === 1 ? '600' : '400';
    ctx.font = `${weight} ${fontSize}px Inter, system-ui, sans-serif`;
    ctx.fillStyle =
      node.task?.checked
        ? palette.nodeTextDone
        : depth === 0
          ? palette.rootText
          : depth === 1
            ? branch.text
            : palette.nodeText;
    ctx.textAlign = 'left';
    ctx.textBaseline = 'middle';

    const lines = wrapLines(ctx, node.text, textMaxW);
    const totalTextH = lines.length * lineHeight;
    let lineY = node.position.y - totalTextH / 2 + lineHeight / 2;
    for (const line of lines) {
      ctx.fillText(line, cursorX, lineY);
      lineY += lineHeight;
    }

    // Progress pill (3/5)
    if (progress.total > 0) {
      const pillLabel = `${progress.done}/${progress.total}`;
      ctx.font = '600 11px Inter, system-ui, sans-serif';
      const pw = Math.max(30, ctx.measureText(pillLabel).width + 14);
      const px = x + w - padX - pw;
      const py = node.position.y - 10;
      const allDone = progress.done === progress.total;
      drawRoundedRect(ctx, px, py, pw, 20, 10);
      ctx.fillStyle = allDone ? palette.successSoft : palette.pillBg;
      ctx.fill();
      ctx.fillStyle = allDone ? palette.successText : palette.pillText;
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText(pillLabel, px + pw / 2, node.position.y);
    }

    // Collapse badge (+N)
    if (node.collapsed) {
      const hidden = getHiddenDescendantCount(doc, id);
      if (hidden > 0) {
        const isLeft = node.side === 'left';
        const badgeText = `+${hidden}`;
        ctx.font = '600 12px Inter, system-ui, sans-serif';
        const bw = Math.max(26, ctx.measureText(badgeText).width + 14);
        const bx = isLeft ? x - 12 - bw : x + w + 12;
        const by = node.position.y - 11;
        ctx.strokeStyle = branch.line;
        ctx.lineWidth = 2;
        ctx.beginPath();
        ctx.moveTo(isLeft ? x : x + w, node.position.y);
        ctx.lineTo(isLeft ? x - 12 : x + w + 12, node.position.y);
        ctx.stroke();

        drawRoundedRect(ctx, bx, by, bw, 22, 11);
        ctx.fillStyle = palette.nodeBg;
        ctx.fill();
        ctx.strokeStyle = branch.line;
        ctx.lineWidth = 1.5;
        ctx.stroke();
        ctx.fillStyle = branch.text;
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';
        ctx.fillText(badgeText, bx + bw / 2, node.position.y);
      }
    }
  }

  ctx.restore();
  return canvas;
}

function triggerBlobDownload(blob: Blob, filename: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export async function exportMindmapAsPng(doc: MindmapDocument): Promise<void> {
  const canvas = renderMindmapToCanvas(doc);
  await new Promise<void>((resolve, reject) => {
    canvas.toBlob(
      (blob) => {
        if (!blob) {
          reject(new Error('PNG konnte nicht erzeugt werden.'));
          return;
        }
        triggerBlobDownload(blob, `${doc.id}.png`);
        resolve();
      },
      'image/png',
    );
  });
}

function decodeBase64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    bytes[i] = bin.charCodeAt(i);
  }
  return bytes;
}

function asciiBytes(str: string): Uint8Array {
  const out = new Uint8Array(str.length);
  for (let i = 0; i < str.length; i++) {
    out[i] = str.charCodeAt(i) & 0xff;
  }
  return out;
}

/**
 * Generates a valid, self-contained PDF 1.4 binary embedding the 2x JPEG image
 * with proportional page dimensions (no CDN, no external PDF library, Safari 15 safe).
 */
export function buildSingleImagePdf(
  jpegBytes: Uint8Array,
  imgWidthPx: number,
  imgHeightPx: number,
): Blob {
  // Choose landscape or portrait A4-scale points (72 pt/in)
  const landscape = imgWidthPx >= imgHeightPx;
  const pageW = landscape ? 842 : 595;
  const pageH = landscape ? 595 : 842;
  const margin = 28;
  const availW = pageW - margin * 2;
  const availH = pageH - margin * 2;

  const ratio = Math.min(availW / imgWidthPx, availH / imgHeightPx);
  const drawW = Number((imgWidthPx * ratio).toFixed(2));
  const drawH = Number((imgHeightPx * ratio).toFixed(2));
  const drawX = Number(((pageW - drawW) / 2).toFixed(2));
  const drawY = Number(((pageH - drawH) / 2).toFixed(2));

  const chunks: Uint8Array[] = [];
  const offsets: number[] = [0]; // obj 0 free entry
  let pos = 0;

  const push = (bytes: Uint8Array) => {
    chunks.push(bytes);
    pos += bytes.length;
  };
  const pushStr = (s: string) => push(asciiBytes(s));

  pushStr('%PDF-1.4\n%\xFF\xFF\xFF\xFF\n');

  // Obj 1: Catalog
  offsets.push(pos);
  pushStr('1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n');

  // Obj 2: Pages
  offsets.push(pos);
  pushStr('2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n');

  // Obj 3: Page
  offsets.push(pos);
  pushStr(
    `3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${pageW} ${pageH}] /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>\nendobj\n`,
  );

  // Obj 4: JPEG Image XObject
  offsets.push(pos);
  pushStr(
    `4 0 obj\n<< /Type /XObject /Subtype /Image /Width ${imgWidthPx} /Height ${imgHeightPx} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${jpegBytes.length} >>\nstream\n`,
  );
  push(jpegBytes);
  pushStr('\nendstream\nendobj\n');

  // Obj 5: Content stream
  const contentStream = `q\n${drawW} 0 0 ${drawH} ${drawX} ${drawY} cm\n/Im0 Do\nQ\n`;
  offsets.push(pos);
  pushStr(
    `5 0 obj\n<< /Length ${contentStream.length} >>\nstream\n${contentStream}endstream\nendobj\n`,
  );

  const xrefPos = pos;
  pushStr(`xref\n0 ${offsets.length}\n`);
  pushStr('0000000000 65535 f \n');
  for (let i = 1; i < offsets.length; i++) {
    const off = String(offsets[i]!).padStart(10, '0');
    pushStr(`${off} 00000 n \n`);
  }

  pushStr(
    `trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n${xrefPos}\n%%EOF\n`,
  );

  const totalLen = chunks.reduce((sum, c) => sum + c.length, 0);
  const merged = new Uint8Array(totalLen);
  let cursor = 0;
  for (const c of chunks) {
    merged.set(c, cursor);
    cursor += c.length;
  }

  return new Blob([merged], { type: 'application/pdf' });
}

export async function exportMindmapAsPdf(doc: MindmapDocument): Promise<void> {
  const canvas = renderMindmapToCanvas(doc);
  const dataUrl = canvas.toDataURL('image/jpeg', 0.92);
  const commaIdx = dataUrl.indexOf(',');
  if (commaIdx === -1) {
    throw new Error('PDF-Export fehlgeschlagen.');
  }
  const jpegBytes = decodeBase64ToBytes(dataUrl.slice(commaIdx + 1));
  const pdfBlob = buildSingleImagePdf(jpegBytes, canvas.width, canvas.height);
  triggerBlobDownload(pdfBlob, `${doc.id}.pdf`);
}
