import React, { useCallback, useEffect, useRef, useState } from 'react';
import { IconBrush, IconClose, IconEraser, IconTrash, IconUndo } from './Icons';

const VIEW_W = 800;
const VIEW_H = 520;

interface SketchPoint {
  x: number;
  y: number;
}

interface SketchStroke {
  id: string;
  color: string;
  width: number;
  points: SketchPoint[];
}

interface SketchColorOption {
  id: string;
  label: string;
  cssVar: string;
  /** Stored stroke color in SVG (works on light paper background) */
  svgStroke: string;
}

const SKETCH_COLORS: readonly SketchColorOption[] = [
  { id: 'ink', label: 'Stift', cssVar: 'var(--mm-sketch-ink)', svgStroke: '#1c1c1e' },
  { id: 'blue', label: 'Blau', cssVar: 'var(--mm-dot-blue)', svgStroke: '#2c5fb3' },
  { id: 'teal', label: 'Petrol', cssVar: 'var(--mm-dot-teal)', svgStroke: '#1a6a74' },
  { id: 'orange', label: 'Kupfer', cssVar: 'var(--mm-dot-orange)', svgStroke: '#9a4a19' },
  { id: 'red', label: 'Ziegel', cssVar: 'var(--mm-dot-red)', svgStroke: '#ad3338' },
  { id: 'purple', label: 'Violett', cssVar: 'var(--mm-dot-purple)', svgStroke: '#6547b0' },
];

const STROKE_WIDTHS: readonly { id: string; label: string; value: number }[] = [
  { id: 'thin', label: 'Dünn', value: 2.5 },
  { id: 'medium', label: 'Mittel', value: 4.5 },
  { id: 'thick', label: 'Dick', value: 8 },
];

function buildSmoothPath(points: SketchPoint[]): string {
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

function serializeStrokesToSvg(strokes: SketchStroke[]): string {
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

function parseSvgStrokes(svgText: string): SketchStroke[] {
  const strokes: SketchStroke[] = [];
  const pathRegex = /<path\b([^>]*)\/?>/gi;
  let match: RegExpExecArray | null = pathRegex.exec(svgText);
  let idx = 0;

  const readAttr = (attrs: string, name: string): string | null => {
    const re = new RegExp(`${name}\\s*=\\s*"([^"]*)"`, 'i');
    const m = re.exec(attrs);
    return m && m[1] !== undefined ? m[1] : null;
  };

  while (match !== null) {
    const attrs = match[1] ?? '';
    const pointsAttr = readAttr(attrs, 'data-points');
    if (pointsAttr) {
      const pts: SketchPoint[] = [];
      const pairs = pointsAttr.trim().split(/\s+/);
      for (const pair of pairs) {
        const parts = pair.split(',');
        if (parts.length === 2) {
          const x = Number(parts[0]);
          const y = Number(parts[1]);
          if (Number.isFinite(x) && Number.isFinite(y)) {
            pts.push({ x, y });
          }
        }
      }
      if (pts.length > 0) {
        const id = readAttr(attrs, 'data-stroke-id') || `s-${idx}`;
        const color = readAttr(attrs, 'data-color') || readAttr(attrs, 'stroke') || '#1c1c1e';
        const width = Number(readAttr(attrs, 'data-width') || readAttr(attrs, 'stroke-width') || '4.5');
        strokes.push({
          id,
          color,
          width: Number.isFinite(width) && width > 0 ? width : 4.5,
          points: pts,
        });
      }
    }
    idx += 1;
    match = pathRegex.exec(svgText);
  }

  return strokes;
}

function pointNearStroke(pt: SketchPoint, stroke: SketchStroke, radius: number): boolean {
  const r2 = (radius + stroke.width / 2) * (radius + stroke.width / 2);
  for (let i = 0; i < stroke.points.length; i++) {
    const p = stroke.points[i]!;
    const dx = p.x - pt.x;
    const dy = p.y - pt.y;
    if (dx * dx + dy * dy <= r2) return true;

    if (i + 1 < stroke.points.length) {
      const q = stroke.points[i + 1]!;
      const vx = q.x - p.x;
      const vy = q.y - p.y;
      const len2 = vx * vx + vy * vy;
      if (len2 > 0.001) {
        const t = Math.max(0, Math.min(1, ((pt.x - p.x) * vx + (pt.y - p.y) * vy) / len2));
        const projX = p.x + t * vx;
        const projY = p.y + t * vy;
        const ddx = pt.x - projX;
        const ddy = pt.y - projY;
        if (ddx * ddx + ddy * ddy <= r2) return true;
      }
    }
  }
  return false;
}

export interface SketchEditorModalProps {
  open: boolean;
  /** Optional URL to load an existing SVG sketch for further editing */
  existingSvgUrl?: string | null;
  onSave: (svg: string, width: number, height: number) => Promise<void>;
  onClose: () => void;
}

export function SketchEditorModal({
  open,
  existingSvgUrl,
  onSave,
  onClose,
}: SketchEditorModalProps): React.ReactElement | null {
  const [strokes, setStrokes] = useState<SketchStroke[]>([]);
  const [undoStack, setUndoStack] = useState<SketchStroke[][]>([]);
  const [activeStroke, setActiveStroke] = useState<SketchStroke | null>(null);
  const [tool, setTool] = useState<'pen' | 'eraser'>('pen');
  const [colorIdx, setColorIdx] = useState<number>(0);
  const [widthIdx, setWidthIdx] = useState<number>(1);
  const [loading, setLoading] = useState<boolean>(false);
  const [saving, setSaving] = useState<boolean>(false);
  const [error, setError] = useState<string | null>(null);

  const svgRef = useRef<SVGSVGElement | null>(null);
  const drawingPointerRef = useRef<number | null>(null);
  const activeStrokeRef = useRef<SketchStroke | null>(null);
  const strokesRef = useRef<SketchStroke[]>(strokes);
  const erasedDuringDragRef = useRef<boolean>(false);
  const preEraseSnapshotRef = useRef<SketchStroke[] | null>(null);

  strokesRef.current = strokes;

  useEffect(() => {
    if (!open) return;
    setError(null);
    setSaving(false);
    setUndoStack([]);
    setActiveStroke(null);
    activeStrokeRef.current = null;

    if (existingSvgUrl) {
      let cancelled = false;
      setLoading(true);
      void fetch(existingSvgUrl, { cache: 'no-store' })
        .then((res) => (res.ok ? res.text() : ''))
        .then((svgText) => {
          if (cancelled) return;
          setStrokes(parseSvgStrokes(svgText));
        })
        .catch(() => {
          if (!cancelled) setStrokes([]);
        })
        .finally(() => {
          if (!cancelled) setLoading(false);
        });
      return () => {
        cancelled = true;
      };
    } else {
      setStrokes([]);
      setLoading(false);
      return undefined;
    }
  }, [open, existingSvgUrl]);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onClose();
      } else if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'z') {
        e.preventDefault();
        setUndoStack((prev) => {
          if (prev.length === 0) return prev;
          const last = prev[prev.length - 1]!;
          setStrokes(last);
          return prev.slice(0, -1);
        });
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, onClose]);

  const toViewPoint = useCallback((clientX: number, clientY: number): SketchPoint => {
    const svg = svgRef.current;
    if (!svg) return { x: 0, y: 0 };
    const rect = svg.getBoundingClientRect();
    const x = ((clientX - rect.left) / Math.max(1, rect.width)) * VIEW_W;
    const y = ((clientY - rect.top) / Math.max(1, rect.height)) * VIEW_H;
    return {
      x: Math.max(0, Math.min(VIEW_W, x)),
      y: Math.max(0, Math.min(VIEW_H, y)),
    };
  }, []);

  const pushUndoSnapshot = useCallback((snapshot: SketchStroke[]) => {
    setUndoStack((prev) => {
      const next = [...prev, snapshot];
      return next.length > 60 ? next.slice(next.length - 60) : next;
    });
  }, []);

  const handlePointerDown = (e: React.PointerEvent<SVGSVGElement>) => {
    if (e.button === 2) return;
    e.preventDefault();
    drawingPointerRef.current = e.pointerId;
    try {
      e.currentTarget.setPointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }

    const pt = toViewPoint(e.clientX, e.clientY);

    if (tool === 'eraser') {
      erasedDuringDragRef.current = false;
      preEraseSnapshotRef.current = strokesRef.current;
      const filtered = strokesRef.current.filter((s) => !pointNearStroke(pt, s, 16));
      if (filtered.length !== strokesRef.current.length) {
        erasedDuringDragRef.current = true;
        setStrokes(filtered);
      }
      return;
    }

    const chosenColor = SKETCH_COLORS[colorIdx] ?? SKETCH_COLORS[0]!;
    const chosenWidth = STROKE_WIDTHS[widthIdx] ?? STROKE_WIDTHS[1]!;
    const newStroke: SketchStroke = {
      id: `s-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 6)}`,
      color: chosenColor.svgStroke,
      width: chosenWidth.value,
      points: [pt],
    };
    activeStrokeRef.current = newStroke;
    setActiveStroke(newStroke);
  };

  const handlePointerMove = (e: React.PointerEvent<SVGSVGElement>) => {
    if (drawingPointerRef.current !== e.pointerId) return;
    e.preventDefault();
    const pt = toViewPoint(e.clientX, e.clientY);

    if (tool === 'eraser') {
      const filtered = strokesRef.current.filter((s) => !pointNearStroke(pt, s, 16));
      if (filtered.length !== strokesRef.current.length) {
        erasedDuringDragRef.current = true;
        setStrokes(filtered);
      }
      return;
    }

    const current = activeStrokeRef.current;
    if (!current) return;
    const last = current.points[current.points.length - 1];
    if (last && Math.hypot(pt.x - last.x, pt.y - last.y) < 1.8) {
      return;
    }
    const updated: SketchStroke = {
      ...current,
      points: [...current.points, pt],
    };
    activeStrokeRef.current = updated;
    setActiveStroke(updated);
  };

  const handlePointerUp = (e: React.PointerEvent<SVGSVGElement>) => {
    if (drawingPointerRef.current !== e.pointerId) return;
    drawingPointerRef.current = null;

    if (tool === 'eraser') {
      if (erasedDuringDragRef.current && preEraseSnapshotRef.current) {
        pushUndoSnapshot(preEraseSnapshotRef.current);
      }
      erasedDuringDragRef.current = false;
      preEraseSnapshotRef.current = null;
      return;
    }

    const finished = activeStrokeRef.current;
    activeStrokeRef.current = null;
    setActiveStroke(null);
    if (finished && finished.points.length > 0) {
      pushUndoSnapshot(strokesRef.current);
      setStrokes((prev) => [...prev, finished]);
    }
  };

  const handleUndo = () => {
    setUndoStack((prev) => {
      if (prev.length === 0) return prev;
      const last = prev[prev.length - 1]!;
      setStrokes(last);
      return prev.slice(0, -1);
    });
  };

  const handleClear = () => {
    if (strokes.length === 0) return;
    pushUndoSnapshot(strokes);
    setStrokes([]);
  };

  const handleSave = async () => {
    setSaving(true);
    setError(null);
    try {
      const svg = serializeStrokesToSvg(strokes);
      await onSave(svg, VIEW_W, VIEW_H);
    } catch (err) {
      setError(
        err instanceof Error ? err.message : 'Skizze konnte nicht gespeichert werden.',
      );
      setSaving(false);
    }
  };

  if (!open) return null;

  return (
    <div
      className="mm-scrim"
      role="presentation"
      onClick={(e) => {
        if (e.target === e.currentTarget && !saving) onClose();
      }}
    >
      <div
        className="mm-sketch-modal mm-glass--sheet"
        role="dialog"
        aria-modal="true"
        aria-labelledby="mm-sketch-title"
      >
        <div className="mm-sketch-head">
          <h2 id="mm-sketch-title" className="mm-dialog-title">
            {existingSvgUrl ? 'Skizze bearbeiten' : 'Neue Skizze'}
          </h2>
          <button
            type="button"
            className="mm-icon-btn"
            onClick={onClose}
            disabled={saving}
            aria-label="Schließen"
          >
            <IconClose size={18} />
          </button>
        </div>

        {/* Drawing Toolbar */}
        <div className="mm-sketch-toolbar" role="toolbar" aria-label="Zeichenwerkzeuge">
          <div className="mm-sketch-tool-group">
            <button
              type="button"
              className={`mm-sketch-tool-btn${tool === 'pen' ? ' is-active' : ''}`}
              onClick={() => setTool('pen')}
              aria-label="Stift"
              aria-pressed={tool === 'pen'}
              title="Stift"
            >
              <IconBrush size={18} />
            </button>
            <button
              type="button"
              className={`mm-sketch-tool-btn${tool === 'eraser' ? ' is-active' : ''}`}
              onClick={() => setTool('eraser')}
              aria-label="Radierer"
              aria-pressed={tool === 'eraser'}
              title="Radierer (Strich berühren)"
            >
              <IconEraser size={18} />
            </button>
          </div>

          <div className="mm-sketch-colors" role="radiogroup" aria-label="Stiftfarbe">
            {SKETCH_COLORS.map((c, idx) => (
              <button
                key={c.id}
                type="button"
                role="radio"
                aria-checked={tool === 'pen' && colorIdx === idx}
                aria-label={c.label}
                title={c.label}
                className={`mm-color-dot-btn${tool === 'pen' && colorIdx === idx ? ' is-selected' : ''}`}
                onClick={() => {
                  setColorIdx(idx);
                  setTool('pen');
                }}
              >
                <span
                  className="mm-color-dot-inner"
                  style={{ backgroundColor: c.cssVar }}
                />
              </button>
            ))}
          </div>

          <div className="mm-sketch-widths" role="radiogroup" aria-label="Strichstärke">
            {STROKE_WIDTHS.map((w, idx) => (
              <button
                key={w.id}
                type="button"
                role="radio"
                aria-checked={widthIdx === idx}
                aria-label={w.label}
                title={w.label}
                className={`mm-sketch-width-btn${widthIdx === idx ? ' is-active' : ''}`}
                onClick={() => {
                  setWidthIdx(idx);
                  setTool('pen');
                }}
              >
                <span
                  className="mm-sketch-width-dot"
                  style={{ width: `${w.value + 3}px`, height: `${w.value + 3}px` }}
                />
              </button>
            ))}
          </div>

          <div className="mm-sketch-tool-group">
            <button
              type="button"
              className="mm-sketch-tool-btn"
              onClick={handleUndo}
              disabled={undoStack.length === 0}
              aria-label="Rückgängig"
              title="Rückgängig (⌘Z)"
            >
              <IconUndo size={18} />
            </button>
            <button
              type="button"
              className="mm-sketch-tool-btn"
              onClick={handleClear}
              disabled={strokes.length === 0}
              aria-label="Leeren"
              title="Alles leeren"
            >
              <IconTrash size={17} />
            </button>
          </div>
        </div>

        {/* SVG Drawing Surface */}
        <div className="mm-sketch-stage">
          {loading ? (
            <div className="mm-sketch-loading">Lade Skizze…</div>
          ) : (
            <svg
              ref={svgRef}
              viewBox={`0 0 ${VIEW_W} ${VIEW_H}`}
              className={`mm-sketch-svg${tool === 'eraser' ? ' is-eraser' : ''}`}
              onPointerDown={handlePointerDown}
              onPointerMove={handlePointerMove}
              onPointerUp={handlePointerUp}
              onPointerCancel={handlePointerUp}
            >
              {strokes.map((s) => (
                <path
                  key={s.id}
                  d={buildSmoothPath(s.points)}
                  fill="none"
                  stroke={s.color}
                  strokeWidth={s.width}
                  strokeLinecap="round"
                  strokeLinejoin="round"
                />
              ))}
              {activeStroke && (
                <path
                  d={buildSmoothPath(activeStroke.points)}
                  fill="none"
                  stroke={activeStroke.color}
                  strokeWidth={activeStroke.width}
                  strokeLinecap="round"
                  strokeLinejoin="round"
                />
              )}
            </svg>
          )}
        </div>

        {error && (
          <div className="mm-conflict-error" role="alert">
            {error}
          </div>
        )}

        <div className="mm-sketch-footer">
          <button
            type="button"
            className="mm-btn mm-btn--tonal"
            onClick={onClose}
            disabled={saving}
          >
            Abbrechen
          </button>
          <button
            type="button"
            className="mm-btn mm-btn--primary"
            onClick={() => void handleSave()}
            disabled={saving || loading || strokes.length === 0}
          >
            {saving ? 'Speichere…' : 'Speichern'}
          </button>
        </div>
      </div>
    </div>
  );
}
