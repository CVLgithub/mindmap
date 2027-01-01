import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  VIEW_H,
  VIEW_W,
  buildSmoothPath,
  parseSvgStrokes,
  serializeStrokesToSvg,
  type SketchPoint,
  type SketchStroke,
} from '../utils/sketch';
import { errorText } from '../utils/errorText';
import { kuerzel } from '../utils/format';
import { hasMod } from '../utils/shortcutKeys';
import { ConfirmDialog } from './Dialogs';
import { DialogShell } from './DialogShell';
import { IconBrush, IconClose, IconEraser, IconTrash, IconUndo } from './Icons';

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
  /** Existing drawing to go on with, null for a new one */
  existingSvgUrl: string | null;
  onSave: (svg: string, width: number, height: number) => Promise<void>;
  onClose: () => void;
}

/** Render it only while it is open. */
export function SketchEditorModal({
  existingSvgUrl,
  onSave,
  onClose,
}: SketchEditorModalProps): React.ReactElement {
  const [strokes, setStrokes] = useState<SketchStroke[]>([]);
  const [undoStack, setUndoStack] = useState<SketchStroke[][]>([]);
  const [activeStroke, setActiveStroke] = useState<SketchStroke | null>(null);
  const [tool, setTool] = useState<'pen' | 'eraser'>('pen');
  const [colorIdx, setColorIdx] = useState<number>(0);
  const [widthIdx, setWidthIdx] = useState<number>(1);
  const [stage, setStage] = useState<'loading' | 'ready' | 'failed' | 'foreign'>(
    existingSvgUrl ? 'loading' : 'ready',
  );
  const [loadAttempt, setLoadAttempt] = useState<number>(0);
  /** The version that is stored, to know whether there is something to lose. */
  const [savedStrokes, setSavedStrokes] = useState<SketchStroke[]>(strokes);
  const [discardOpen, setDiscardOpen] = useState<boolean>(false);
  const [saving, setSaving] = useState<boolean>(false);
  const [error, setError] = useState<string | null>(null);

  const svgRef = useRef<SVGSVGElement | null>(null);
  const drawingPointerRef = useRef<number | null>(null);
  const activeStrokeRef = useRef<SketchStroke | null>(null);
  const strokesRef = useRef<SketchStroke[]>(strokes);
  const erasedDuringDragRef = useRef<boolean>(false);
  const preEraseSnapshotRef = useRef<SketchStroke[] | null>(null);

  strokesRef.current = strokes;

  const dirty =
    activeStroke !== null ||
    (strokes !== savedStrokes && (strokes.length > 0 || savedStrokes.length > 0));

  useEffect(() => {
    if (!existingSvgUrl) return;
    let cancelled = false;
    setStage('loading');
    fetch(existingSvgUrl, { cache: 'no-store' })
      .then((res) => (res.ok ? res.text() : Promise.reject(new Error(String(res.status)))))
      .then((svgText) => {
        if (cancelled) return;
        const loaded = parseSvgStrokes(svgText);
        setStrokes(loaded ?? []);
        setSavedStrokes(loaded ?? []);
        setStage(loaded ? 'ready' : 'foreign');
      })
      .catch(() => {
        if (!cancelled) setStage('failed');
      });
    return () => {
      cancelled = true;
    };
  }, [existingSvgUrl, loadAttempt]);

  const handleUndo = useCallback(() => {
    const last = undoStack[undoStack.length - 1];
    if (!last) return;
    setStrokes(last);
    setUndoStack(undoStack.slice(0, -1));
  }, [undoStack]);

  useEffect(() => {
    if (discardOpen) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (hasMod(e) && e.key.toLowerCase() === 'z') {
        e.preventDefault();
        handleUndo();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [discardOpen, handleUndo]);

  // Closing the tab would lose the drawing as well
  useEffect(() => {
    if (!dirty) return;
    const onBeforeUnload = (e: BeforeUnloadEvent) => e.preventDefault();
    window.addEventListener('beforeunload', onBeforeUnload);
    return () => window.removeEventListener('beforeunload', onBeforeUnload);
  }, [dirty]);

  const requestClose = () => {
    if (dirty) setDiscardOpen(true);
    else onClose();
  };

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
    // A second finger or the palm must not replace the stroke being drawn
    if (e.button === 2 || saving || drawingPointerRef.current !== null) return;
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
      setError(errorText(err, 'Skizze konnte nicht gespeichert werden.'));
      setSaving(false);
    }
  };

  return (
    <>
      <DialogShell
        className="mm-sketch-modal"
        labelledBy="mm-sketch-title"
        onClose={requestClose}
        canClose={!saving}
        closeOnScrim={!dirty}
      >
        <div className="mm-sketch-head">
          <h2 id="mm-sketch-title" className="mm-dialog-title">
            {existingSvgUrl ? 'Skizze bearbeiten' : 'Neue Skizze'}
          </h2>
          <button
            type="button"
            className="mm-icon-btn"
            onClick={requestClose}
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
              title={`Rückgängig (${kuerzel('mod+Z')})`}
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
          {stage === 'loading' ? (
            <div className="mm-sketch-loading">Lade Skizze…</div>
          ) : stage === 'failed' ? (
            <div className="mm-sketch-loading" role="alert">
              <span>Die Skizze konnte nicht geladen werden.</span>
              <button
                type="button"
                className="mm-btn mm-btn--tonal"
                onClick={() => setLoadAttempt((n) => n + 1)}
              >
                Erneut versuchen
              </button>
            </div>
          ) : stage === 'foreign' ? (
            <div className="mm-sketch-loading" role="alert">
              Diese Grafik stammt nicht aus dem Skizzen-Editor und lässt sich nur ansehen.
            </div>
          ) : (
            <svg
              ref={svgRef}
              viewBox={`0 0 ${VIEW_W} ${VIEW_H}`}
              className={`mm-sketch-svg${tool === 'eraser' ? ' is-eraser' : ''}`}
              onPointerDown={handlePointerDown}
              onPointerMove={handlePointerMove}
              onPointerUp={handlePointerUp}
              onPointerCancel={handlePointerUp}
              onLostPointerCapture={handlePointerUp}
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
            onClick={requestClose}
            disabled={saving}
          >
            Abbrechen
          </button>
          <button
            type="button"
            className="mm-btn mm-btn--primary"
            onClick={() => void handleSave()}
            disabled={saving || stage !== 'ready' || strokes.length === 0}
          >
            {saving ? 'Speichere…' : 'Speichern'}
          </button>
        </div>
      </DialogShell>
      <ConfirmDialog
        open={discardOpen}
        title="Skizze verwerfen?"
        description="Was du gerade gezeichnet hast, geht verloren."
        cancelLabel="Weiterzeichnen"
        confirmLabel="Verwerfen"
        onCancel={() => setDiscardOpen(false)}
        onConfirm={onClose}
      />
    </>
  );
}
