import React, { useEffect, useRef, useState } from 'react';

/** Width of the button behind the row. */
const ACTION_PX = 88;
/** From here on it is a swipe, not a tap. */
const START_PX = 10;
const LONG_PRESS_MS = 500;

interface SwipeRowProps {
  /** Becomes `data-row`. */
  rowId: string;
  className: string;
  actionLabel: string;
  onAction: () => void;
  onLongPress: () => void;
  children: React.ReactNode;
}

/** List row on the iPhone: swiping left uncovers a red button, a long press opens the menu (DESIGN.md §5.1). */
export function SwipeRow({
  rowId,
  className,
  actionLabel,
  onAction,
  onLongPress,
  children,
}: SwipeRowProps): React.ReactElement {
  const rowRef = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState(false);
  /** How far the row follows the finger right now, null without a swipe. */
  const [offset, setOffset] = useState<number | null>(null);
  const touchRef = useRef<{ x: number; y: number; swiping: boolean } | null>(null);
  const timerRef = useRef<number | null>(null);
  /** The click at the end of a swipe or long press does not open the map. */
  const ignoreClickRef = useRef(false);

  const stopTimer = () => {
    if (timerRef.current !== null) window.clearTimeout(timerRef.current);
    timerRef.current = null;
  };
  useEffect(() => stopTimer, []);

  // A touch anywhere else closes it
  useEffect(() => {
    if (!open) return;
    const onPointerDown = (e: PointerEvent) => {
      if (!rowRef.current?.contains(e.target as Node)) setOpen(false);
    };
    document.addEventListener('pointerdown', onPointerDown, true);
    return () => document.removeEventListener('pointerdown', onPointerDown, true);
  }, [open]);

  const position = (x: number): number =>
    Math.max(-ACTION_PX, Math.min(0, (open ? -ACTION_PX : 0) + x - touchRef.current!.x));

  const onPointerDown = (e: React.PointerEvent) => {
    if (e.pointerType === 'mouse' || !e.isPrimary) return;
    // A tap on the uncovered row only covers the button again
    ignoreClickRef.current = open;
    touchRef.current = { x: e.clientX, y: e.clientY, swiping: false };
    stopTimer();
    timerRef.current = window.setTimeout(() => {
      touchRef.current = null;
      ignoreClickRef.current = true;
      setOpen(false);
      onLongPress();
    }, LONG_PRESS_MS);
  };

  const onPointerMove = (e: React.PointerEvent) => {
    const touch = touchRef.current;
    if (!touch) return;
    if (!touch.swiping) {
      const dx = Math.abs(e.clientX - touch.x);
      const dy = Math.abs(e.clientY - touch.y);
      if (Math.max(dx, dy) < START_PX) return;
      stopTimer();
      if (dy >= dx) {
        touchRef.current = null; // the list scrolls
        return;
      }
      touch.swiping = true;
      ignoreClickRef.current = true;
      e.currentTarget.setPointerCapture(e.pointerId);
    }
    setOffset(position(e.clientX));
  };

  const onPointerEnd = (e: React.PointerEvent) => {
    stopTimer();
    const touch = touchRef.current;
    if (touch?.swiping) {
      if (e.type === 'pointerup') setOpen(position(e.clientX) < -ACTION_PX / 2);
    } else if (touch && open) {
      setOpen(false);
    }
    touchRef.current = null;
    setOffset(null);
  };

  const x = offset ?? (open ? -ACTION_PX : 0);
  return (
    <div ref={rowRef} data-row={rowId} className={`${className} mm-swipe-row`}>
      {x !== 0 && (
        <button
          type="button"
          className="mm-swipe-action"
          onClick={() => {
            setOpen(false);
            onAction();
          }}
        >
          {actionLabel}
        </button>
      )}
      <div
        className={`mm-swipe-content${offset === null ? '' : ' is-following'}`}
        style={{ transform: x === 0 ? undefined : `translateX(${x}px)` }}
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={onPointerEnd}
        onPointerCancel={onPointerEnd}
        onClickCapture={(e) => {
          if (!ignoreClickRef.current) return;
          ignoreClickRef.current = false;
          e.preventDefault();
          e.stopPropagation();
        }}
      >
        {children}
      </div>
    </div>
  );
}
