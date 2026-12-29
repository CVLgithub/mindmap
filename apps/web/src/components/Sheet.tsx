import React, { useRef } from 'react';
import { DialogShell } from './DialogShell';

/** Pulled down this far, or fast, the sheet closes. */
const CLOSE_PX = 80;
const CLOSE_PX_PER_MS = 0.5;
const SETTLE_MS = 180;
/** The speed counts over this last stretch, single events are too uneven. */
const SPEED_MS = 100;

interface SheetProps {
  title: string;
  label: string;
  initialFocus?: React.RefObject<HTMLElement>;
  onClose: () => void;
  children: React.ReactNode;
}

/** Sheet from the lower edge, above the keyboard. Its head can be pulled down (DESIGN.md §5.2). */
export function Sheet({
  title,
  label,
  initialFocus,
  onClose,
  children,
}: SheetProps): React.ReactElement {
  const frameRef = useRef<HTMLDivElement | null>(null);
  const pullRef = useRef<{ startY: number; points: { y: number; at: number }[] } | null>(null);

  const move = (y: number, animated: boolean) => {
    const frame = frameRef.current;
    if (!frame) return;
    frame.style.transition = animated ? `transform ${SETTLE_MS}ms var(--mm-ease-out)` : 'none';
    frame.style.transform = y > 0 ? `translateY(${y}px)` : '';
  };

  const onPointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if ((e.target as HTMLElement).closest('button') || pullRef.current) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    pullRef.current = { startY: e.clientY, points: [{ y: e.clientY, at: e.timeStamp }] };
  };

  const onPointerMove = (e: React.PointerEvent) => {
    const pull = pullRef.current;
    if (!pull) return;
    pull.points = pull.points.filter((point) => e.timeStamp - point.at <= SPEED_MS);
    pull.points.push({ y: e.clientY, at: e.timeStamp });
    move(e.clientY - pull.startY, false);
  };

  const onPointerEnd = (e: React.PointerEvent) => {
    const pull = pullRef.current;
    if (!pull) return;
    pullRef.current = null;
    const first = pull.points[0]!;
    const last = pull.points[pull.points.length - 1]!;
    const distance = last.y - pull.startY;
    const speed = (last.y - first.y) / Math.max(1, last.at - first.at);
    // A finger that rested before it was lifted did not swipe
    const swiped = speed > CLOSE_PX_PER_MS && e.timeStamp - last.at < 80 && distance > 10;
    if (e.type === 'pointercancel' || (distance < CLOSE_PX && !swiped)) {
      move(0, true);
      return;
    }
    move(frameRef.current?.offsetHeight ?? 0, true);
    window.setTimeout(onClose, SETTLE_MS - 20);
  };

  return (
    <DialogShell
      className="mm-sheet"
      label={label}
      scrimClassName="mm-scrim--sheet"
      initialFocus={initialFocus}
      frameRef={frameRef}
      onClose={onClose}
    >
      <div
        className="mm-sheet-head"
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={onPointerEnd}
        onPointerCancel={onPointerEnd}
      >
        <div className="mm-sheet-handle" aria-hidden="true" />
        <h2 className="mm-dialog-title">{title}</h2>
        <button type="button" className="mm-sheet-done" onClick={onClose}>
          Fertig
        </button>
      </div>
      <div className="mm-sheet-body">{children}</div>
    </DialogShell>
  );
}
