import { useEffect, useRef } from 'react';

const IGNORE_INPUT_MS = 400;

/**
 * For dialogs that decide about the user's work. They may open while someone is typing, so everything
 * in the first moment is ignored, no button has the focus, and only Enter chooses the default.
 */
export function useDecisionDialog(
  open: boolean,
  actions: { onEnter: () => void; onEscape: () => void },
): {
  dialogRef: React.RefObject<HTMLDivElement>;
  onClickCapture: (e: React.MouseEvent) => void;
} {
  const dialogRef = useRef<HTMLDivElement>(null);
  const readyAt = useRef(0);
  const actionsRef = useRef(actions);
  actionsRef.current = actions;

  useEffect(() => {
    if (!open) return;
    readyAt.current = performance.now() + IGNORE_INPUT_MS;
    dialogRef.current?.focus({ preventScroll: true });
    const onKeyDown = (e: KeyboardEvent) => {
      const early = performance.now() < readyAt.current;
      const onButton = e.target instanceof HTMLElement && e.target.closest('button') !== null;
      if (!early && e.key === 'Escape') actionsRef.current.onEscape();
      else if (!early && e.key === 'Enter' && !onButton && !e.repeat) actionsRef.current.onEnter();
      else if (!early && (onButton || (e.key !== ' ' && e.key !== 'Enter'))) return;
      e.preventDefault();
      e.stopPropagation();
    };
    window.addEventListener('keydown', onKeyDown, true);
    return () => window.removeEventListener('keydown', onKeyDown, true);
  }, [open]);

  return {
    dialogRef,
    onClickCapture: (e) => {
      if (performance.now() >= readyAt.current) return;
      e.preventDefault();
      e.stopPropagation();
    },
  };
}
