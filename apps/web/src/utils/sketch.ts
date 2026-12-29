/** Drawings are stored as SVG. Each path carries its original points, only those can be edited again. */
export const VIEW_W = 800;
export const VIEW_H = 520;

export interface SketchPoint {
  x: number;
  y: number;
}

export interface SketchStroke {
  id: string;
  color: string;
  width: number;
  points: SketchPoint[];
}

export function buildSmoothPath(points: SketchPoint[]): string {
  if (points.length === 0) return '';
  const first = points[0]!;
  if (points.length === 1) {
    return `M ${first.x.toFixed(1)} ${first.y.toFixed(1)} L ${(first.x + 0.1).toFixed(1)} ${first.y.toFixed(1)}`;
  }
  if (points.length === 2) {
    const second = points[1]!;
    return `M ${first.x.toFixed(1)} ${first.y.toFixed(1)} L ${second.x.toFixed(1)} ${second.y.toFixed(1)}`;
  }

  let d = `M ${first.x.toFixed(1)} ${first.y.toFixed(1)}`;
  for (let i = 1; i < points.length - 1; i++) {
    const curr = points[i]!;
    const next = points[i + 1]!;
    const midX = (curr.x + next.x) / 2;
    const midY = (curr.y + next.y) / 2;
    d += ` Q ${curr.x.toFixed(1)} ${curr.y.toFixed(1)} ${midX.toFixed(1)} ${midY.toFixed(1)}`;
  }
  const last = points[points.length - 1]!;
  d += ` L ${last.x.toFixed(1)} ${last.y.toFixed(1)}`;
  return d;
}

function escapeXmlAttr(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/"/g, '&quot;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

export function serializeStrokesToSvg(strokes: SketchStroke[]): string {
  const pathLines = strokes.map((s) => {
    const d = buildSmoothPath(s.points);
    const ptsAttr = s.points
      .map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`)
      .join(' ');
    return `  <path data-stroke-id="${escapeXmlAttr(s.id)}" data-color="${escapeXmlAttr(s.color)}" data-width="${s.width}" data-points="${escapeXmlAttr(ptsAttr)}" d="${d}" fill="none" stroke="${escapeXmlAttr(s.color)}" stroke-width="${s.width}" stroke-linecap="round" stroke-linejoin="round" />`;
  });

  return [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${VIEW_W} ${VIEW_H}" width="${VIEW_W}" height="${VIEW_H}">`,
    ...pathLines,
    '</svg>',
    '',
  ].join('\n');
}

function readAttr(attrs: string, name: string): string | null {
  return new RegExp(`(?:^|\\s)${name}\\s*=\\s*"([^"]*)"`, 'i').exec(attrs)?.[1] ?? null;
}

/**
 * The strokes of a drawing made here or in the macOS app. Returns null for any other content: opening
 * and saving it would lose whatever is not a stroke.
 */
export function parseSvgStrokes(svgText: string): SketchStroke[] | null {
  if (!/<svg\b/i.test(svgText)) return null;
  const strokes: SketchStroke[] = [];
  let foreign = false;

  const rest = svgText.replace(/<path\b([^>]*)>/gi, (_, attrs: string) => {
    const points = (readAttr(attrs, 'data-points') ?? '')
      .split(/\s+/)
      .map((pair) => pair.split(',').map(Number))
      .flatMap(([x, y]) =>
        x !== undefined && y !== undefined && Number.isFinite(x) && Number.isFinite(y)
          ? [{ x, y }]
          : [],
      );
    if (points.length === 0) foreign = true;
    const width = Number(readAttr(attrs, 'data-width') ?? readAttr(attrs, 'stroke-width'));
    strokes.push({
      id: readAttr(attrs, 'data-stroke-id') || `s-${strokes.length}`,
      color: readAttr(attrs, 'data-color') || readAttr(attrs, 'stroke') || '#1c1c1e',
      width: width > 0 ? width : 4.5,
      points,
    });
    return '';
  });

  // Besides strokes there may only be the frame, from the macOS app with a white background
  const others = rest
    .replace(/<rect width="100%" height="100%" fill="#ffffff"\/>/i, '')
    .replace(/<\?xml[^>]*>|<!--[\s\S]*?-->|<svg\b[^>]*>|<\/(?:svg|path)>/gi, '');
  return foreign || others.trim() !== '' ? null : strokes;
}
