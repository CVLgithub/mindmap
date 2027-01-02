import {
  getAllTaskProgress,
  getHiddenDescendantCount,
  type MindmapDocument,
  type NodeAttachment,
  type NodeColorId,
} from '@mindmap/core';
import { assetUrl } from '../api/client';
import { downloadBlob, fileNameOf } from './downloadMap';
import {
  BADGE_FONT,
  CHECKBOX_SPACE,
  CHIP_FONT,
  CHIP_HEIGHT,
  exportCrossLinkRoutes,
  exportScale,
  LABEL_FONT,
  layoutForExport,
  PILL_FONT,
  pillWidth,
  tierOf,
  type MeasureText,
} from './exportLayout';
import { computeEffectiveColors } from './format';

/** Always the light colours of tokens.css, whatever the app shows: the picture is made for paper. */
export const EXPORT_COLORS = {
  '--mm-node-root-bg': '#1c1c1e',
  '--mm-node-root-text': '#ffffff',
  '--mm-node-bg': '#ffffff',
  '--mm-node-border': 'rgba(17, 17, 20, 0.10)',
  '--mm-node-text': '#1c1c1e',
  '--mm-node-text-done': '#6e6e76',
  '--mm-link': '#6e6e76',
  '--mm-link-label-bg': '#ffffff',
  '--mm-link-label-text': '#4f4f56',
  '--mm-pill': '#ececf0',
  '--mm-text-secondary': '#62626a',
  '--mm-success': '#16803f',
  '--mm-success-soft': 'rgba(22, 128, 63, 0.12)',
  '--mm-success-text': '#15703a',
  '--mm-check-mark': '#ffffff',
  '--mm-border-control': '#8a8a92',
} as const;

export const EXPORT_BRANCH_COLORS: Record<
  NodeColorId,
  { text: string; fill: string; border: string; line: string }
> = {
  blue: { text: '#2c5fb3', fill: '#ecf1f8', border: '#afc2e2', line: '#5a82c4' },
  teal: { text: '#1a6a74', fill: '#eaf2f2', border: '#a8c6ca', line: '#4c8b93' },
  green: { text: '#276b43', fill: '#ecf2ee', border: '#adc7b8', line: '#578c6c' },
  amber: { text: '#6b5d17', fill: '#f2f0ea', border: '#c7c1a7', line: '#8c814a' },
  orange: { text: '#9a4a19', fill: '#f6efea', border: '#d9baa8', line: '#b0724c' },
  red: { text: '#ad3338', fill: '#f8eded', border: '#e0b1b3', line: '#bf6064' },
  purple: { text: '#6547b0', fill: '#f1eef8', border: '#c4b9e1', line: '#876fc1' },
  slate: { text: '#525d6b', fill: '#eff0f2', border: '#bdc1c7', line: '#78818c' },
};

const MARGIN = 48;
const IMAGE_TIMEOUT_MS = 15_000;
const PARALLEL_IMAGES = 4;

export interface VisualExportOptions {
  /** Leaves out what is collapsed on screen, otherwise everything is exported. */
  skipCollapsed: boolean;
}

function loadImage(url: string): Promise<HTMLImageElement | null> {
  return new Promise((resolve) => {
    const image = new Image();
    const timer = window.setTimeout(() => resolve(null), IMAGE_TIMEOUT_MS);
    const finish = (result: HTMLImageElement | null) => {
      window.clearTimeout(timer);
      resolve(result);
    };
    image.onload = () => finish(image);
    image.onerror = () => finish(null);
    image.src = url;
  });
}

/** The images that could be loaded, by the id of the attachment. */
async function loadImages(
  mapId: string,
  attachments: NodeAttachment[],
): Promise<Map<string, HTMLImageElement>> {
  const images = new Map<string, HTMLImageElement>();
  const queue = [...attachments];
  const work = async () => {
    for (let next = queue.shift(); next; next = queue.shift()) {
      const image = await loadImage(assetUrl(mapId, next.filename, next.createdAt));
      if (image) images.set(next.id, image);
    }
  };
  await Promise.all(Array.from({ length: PARALLEL_IMAGES }, work));
  return images;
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

/** Draws the whole map on white. Resolves with the number of images that could not be loaded. */
async function renderMindmapToCanvas(
  source: MindmapDocument,
  { skipCollapsed }: VisualExportOptions,
): Promise<{ canvas: HTMLCanvasElement; missingImages: number }> {
  const canvas = document.createElement('canvas');
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('Canvas 2D context unavailable');
  const measure: MeasureText = (text, font) => {
    ctx.font = font;
    return ctx.measureText(text).width;
  };

  const progress = getAllTaskProgress(source);
  const layout = (imageSizes: Map<string, { width: number; height: number }>) =>
    layoutForExport(source, { skipCollapsed, measure, imageSizes, progress });
  const attachments = layout(new Map()).ids.flatMap((id) => source.nodes[id]!.attachments);
  const [images] = await Promise.all([loadImages(source.id, attachments), document.fonts?.ready]);
  const sizes = new Map(
    attachments
      .filter(({ id }) => images.has(id))
      .map(({ id, width = 0, height = 0 }) => {
        const image = images.get(id)!;
        // An SVG without its own size reports 0 in some browsers
        return [id, { width: image.naturalWidth || width, height: image.naturalHeight || height }];
      }),
  );
  const { doc, ids, depths, contents } = layout(sizes);

  const colors = EXPORT_COLORS;
  const effectiveColors = computeEffectiveColors(doc);
  const branchOf = (id: string) => EXPORT_BRANCH_COLORS[effectiveColors.get(id) ?? 'slate'];
  const links = exportCrossLinkRoutes(doc, ids);

  const xs: number[] = [];
  const ys: number[] = [];
  for (const id of ids) {
    const { position, size, collapsed } = doc.nodes[id]!;
    const badge = collapsed ? 70 : 0;
    xs.push(position.x - size.width / 2 - badge, position.x + size.width / 2 + badge);
    ys.push(position.y - size.height / 2, position.y + size.height / 2);
  }
  for (const { link, route } of links) {
    xs.push(route.bounds.left, route.bounds.right);
    ys.push(route.bounds.top, route.bounds.bottom);
    const trimmed = link.label.trim();
    if (trimmed) {
      const half = measure(trimmed, LABEL_FONT) / 2 + 10;
      xs.push(route.labelPoint.x - half, route.labelPoint.x + half);
      ys.push(route.labelPoint.y - 12, route.labelPoint.y + 12);
    }
  }
  const smallest = (values: number[]) => values.reduce((a, b) => Math.min(a, b));
  const largest = (values: number[]) => values.reduce((a, b) => Math.max(a, b));
  const left = smallest(xs) - MARGIN;
  const top = smallest(ys) - MARGIN;
  const width = largest(xs) + MARGIN - left;
  const height = largest(ys) + MARGIN - top;

  const scale = exportScale({ width, height }, navigator.maxTouchPoints > 0 ? 16_000_000 : 50_000_000);
  canvas.width = Math.floor(width * scale);
  canvas.height = Math.floor(height * scale);
  ctx.fillStyle = '#ffffff';
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.scale(scale, scale);
  ctx.translate(-left, -top);

  // 1. Branches
  ctx.lineCap = 'round';
  for (const id of ids) {
    const node = doc.nodes[id]!;
    const parent = node.parentId ? doc.nodes[node.parentId] : undefined;
    if (!parent) continue;
    const depth = depths.get(id) ?? 1;
    const relX = node.position.x - parent.position.x;
    const relY = node.position.y - parent.position.y;
    const horizOverlap =
      Math.abs(relX) < (parent.size.width + node.size.width) * 0.42;
    const vertSeparated =
      Math.abs(relY) > (parent.size.height + node.size.height) * 0.55;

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
    ctx.strokeStyle = branchOf(id).line;
    ctx.lineWidth = depth === 1 ? 3 : depth === 2 ? 2 : 1.5;
    ctx.stroke();
  }

  // 2. Cross links
  for (const { link, route } of links) {
    const { start, control1, control2, end } = route.curve;
    const strokeColor = link.color ? EXPORT_BRANCH_COLORS[link.color].line : colors['--mm-link'];
    ctx.strokeStyle = strokeColor;
    ctx.lineWidth = 1.5;
    ctx.setLineDash([6, 4]);
    ctx.beginPath();
    ctx.moveTo(start.x, start.y);
    ctx.bezierCurveTo(control1.x, control1.y, control2.x, control2.y, end.x, end.y);
    ctx.stroke();
    ctx.setLineDash([]);

    ctx.beginPath();
    ctx.moveTo(route.arrowLeft.x, route.arrowLeft.y);
    ctx.lineTo(end.x, end.y);
    ctx.lineTo(route.arrowRight.x, route.arrowRight.y);
    ctx.stroke();

    const trimmed = link.label.trim();
    if (trimmed) {
      const labelWidth = measure(trimmed, LABEL_FONT) + 16;
      drawRoundedRect(
        ctx,
        route.labelPoint.x - labelWidth / 2,
        route.labelPoint.y - 11,
        labelWidth,
        22,
        11,
      );
      ctx.fillStyle = colors['--mm-link-label-bg'];
      ctx.fill();
      ctx.strokeStyle = colors['--mm-node-border'];
      ctx.lineWidth = 1;
      ctx.stroke();
      drawCentered(
        ctx,
        trimmed,
        route.labelPoint.x,
        route.labelPoint.y,
        LABEL_FONT,
        colors['--mm-link-label-text'],
      );
    }
  }

  // 3. Nodes
  for (const id of ids) {
    const node = doc.nodes[id]!;
    const { lines, textHeight, images: placed, chips } = contents.get(id)!;
    const depth = depths.get(id) ?? 0;
    const tier = tierOf(depth);
    const branch = branchOf(id);
    const { width: w, height: h } = node.size;
    const x = node.position.x - w / 2;
    const y = node.position.y - h / 2;
    const middleY = y + textHeight / 2;

    drawRoundedRect(ctx, x, y, w, h, depth === 0 ? 18 : depth === 1 ? 14 : 10);
    if (depth === 0) {
      ctx.fillStyle = colors['--mm-node-root-bg'];
      ctx.fill();
    } else {
      ctx.fillStyle = depth === 1 ? branch.fill : colors['--mm-node-bg'];
      ctx.fill();
      ctx.strokeStyle = depth === 1 ? branch.border : colors['--mm-node-border'];
      ctx.lineWidth = depth === 1 ? 1.5 : 1;
      ctx.stroke();
      if (depth > 1 && node.color !== null) {
        drawRoundedRect(ctx, x, y + 1, 3, h - 2, 2);
        ctx.fillStyle = branch.line;
        ctx.fill();
      }
    }

    let textX = x + tier.padX;
    if (node.task) {
      drawCheckbox(ctx, textX, middleY - 9, node.task.checked);
      textX += CHECKBOX_SPACE;
    }

    ctx.font = tier.font;
    ctx.textAlign = 'left';
    ctx.textBaseline = 'middle';
    ctx.fillStyle = node.task?.checked
      ? colors['--mm-node-text-done']
      : [colors['--mm-node-root-text'], branch.text][depth] ?? colors['--mm-node-text'];
    lines.forEach((line, i) => {
      ctx.fillText(line, textX, middleY + (i - (lines.length - 1) / 2) * tier.lineHeight);
    });

    const tasks = progress.get(id);
    if (tasks && tasks.total > 0) {
      const pill = pillWidth(tasks, measure);
      const pillX = x + w - tier.padX - pill;
      const allDone = tasks.done === tasks.total;
      drawRoundedRect(ctx, pillX, middleY - 10, pill, 20, 10);
      if (depth === 0) {
        ctx.fillStyle = '#ffffff';
        ctx.fill();
      }
      ctx.fillStyle = colors[allDone ? '--mm-success-soft' : '--mm-pill'];
      ctx.fill();
      const color = colors[allDone ? '--mm-success-text' : '--mm-text-secondary'];
      drawCentered(ctx, `${tasks.done}/${tasks.total}`, pillX + pill / 2, middleY, PILL_FONT, color);
    }

    for (const place of placed) {
      drawImage(ctx, images.get(place.id), x + place.x, y + place.y, place.width, place.height);
    }
    for (const chip of chips) {
      drawRoundedRect(ctx, x + chip.x, y + chip.y, chip.width, CHIP_HEIGHT, CHIP_HEIGHT / 2);
      ctx.fillStyle = colors['--mm-pill'];
      ctx.fill();
      const color = colors['--mm-text-secondary'];
      drawCentered(ctx, chip.text, x + chip.x + chip.width / 2, y + chip.y + 12, CHIP_FONT, color);
    }

    const hidden = getHiddenDescendantCount(doc, id);
    if (hidden > 0) {
      const badge = Math.max(26, measure(`+${hidden}`, BADGE_FONT) + 14);
      const sign = node.side === 'left' ? -1 : 1;
      const edge = node.position.x + (sign * w) / 2;
      const badgeX = sign > 0 ? edge + 12 : edge - 12 - badge;
      ctx.strokeStyle = branch.line;
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.moveTo(edge, node.position.y);
      ctx.lineTo(edge + sign * 12, node.position.y);
      ctx.stroke();
      drawRoundedRect(ctx, badgeX, node.position.y - 11, badge, 22, 11);
      ctx.fillStyle = colors['--mm-node-bg'];
      ctx.fill();
      ctx.lineWidth = 1.5;
      ctx.stroke();
      drawCentered(ctx, `+${hidden}`, badgeX + badge / 2, node.position.y, BADGE_FONT, branch.text);
    }
  }

  return { canvas, missingImages: attachments.length - images.size };
}

function drawCentered(
  ctx: CanvasRenderingContext2D,
  text: string,
  x: number,
  y: number,
  font: string,
  color: string,
): void {
  ctx.font = font;
  ctx.fillStyle = color;
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  ctx.fillText(text, x, y);
}

function drawCheckbox(ctx: CanvasRenderingContext2D, x: number, y: number, checked: boolean): void {
  drawRoundedRect(ctx, x, y, 18, 18, 5);
  if (!checked) {
    ctx.strokeStyle = EXPORT_COLORS['--mm-border-control'];
    ctx.lineWidth = 1.5;
    ctx.stroke();
    return;
  }
  ctx.fillStyle = EXPORT_COLORS['--mm-success'];
  ctx.fill();
  ctx.strokeStyle = EXPORT_COLORS['--mm-check-mark'];
  ctx.lineWidth = 2;
  ctx.beginPath();
  ctx.moveTo(x + 4, y + 9.2);
  ctx.lineTo(x + 7.5, y + 12.8);
  ctx.lineTo(x + 14, y + 5.8);
  ctx.stroke();
}

/** Without an image, a frame that says so. */
function drawImage(
  ctx: CanvasRenderingContext2D,
  image: HTMLImageElement | undefined,
  x: number,
  y: number,
  width: number,
  height: number,
): void {
  drawRoundedRect(ctx, x, y, width, height, 8);
  ctx.fillStyle = '#ffffff';
  ctx.fill();
  if (image) {
    ctx.save();
    ctx.clip();
    ctx.drawImage(image, x, y, width, height);
    ctx.restore();
  } else {
    const color = EXPORT_COLORS['--mm-text-secondary'];
    drawCentered(ctx, 'Bild fehlt', x + width / 2, y + height / 2, LABEL_FONT, color);
  }
  drawRoundedRect(ctx, x, y, width, height, 8);
  ctx.setLineDash(image ? [] : [4, 3]);
  ctx.strokeStyle = EXPORT_COLORS[image ? '--mm-node-border' : '--mm-border-control'];
  ctx.lineWidth = 1;
  ctx.stroke();
  ctx.setLineDash([]);
}

function toBlob(canvas: HTMLCanvasElement, type: string, quality?: number): Promise<Blob> {
  return new Promise((resolve, reject) => {
    canvas.toBlob(
      (blob) => (blob ? resolve(blob) : reject(new Error('Canvas could not be encoded'))),
      type,
      quality,
    );
  });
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
function buildSingleImagePdf(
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

/** Resolves with the number of images missing in the file. */
export async function exportMindmapAsPng(
  doc: MindmapDocument,
  options: VisualExportOptions,
): Promise<number> {
  const { canvas, missingImages } = await renderMindmapToCanvas(doc, options);
  downloadBlob(await toBlob(canvas, 'image/png'), fileNameOf(doc, 'png'));
  return missingImages;
}

/** Resolves with the number of images missing in the file. */
export async function exportMindmapAsPdf(
  doc: MindmapDocument,
  options: VisualExportOptions,
): Promise<number> {
  const { canvas, missingImages } = await renderMindmapToCanvas(doc, options);
  const jpeg = new Uint8Array(await (await toBlob(canvas, 'image/jpeg', 0.92)).arrayBuffer());
  downloadBlob(buildSingleImagePdf(jpeg, canvas.width, canvas.height), fileNameOf(doc, 'pdf'));
  return missingImages;
}
