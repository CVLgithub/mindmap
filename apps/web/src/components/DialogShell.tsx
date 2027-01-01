import React, { useEffect, useLayoutEffect, useRef } from 'react';
import { isComposing } from '../utils/isComposing';
import { backStack } from '../utils/backStack';
import { nextTabStop, pushDialog } from '../utils/dialogStack';
import { focusActiveMapView } from '../utils/landmarks';

const IGNORE_INPUT_MS = 400;

interface DialogShellProps {
  className: string;
  scrimClassName?: string;
  role?: 'dialog' | 'alertdialog';
  label?: string;
  labelledBy?: string;
  describedBy?: string;
  /** Gets the focus on opening, otherwise the dialog itself does. */
  initialFocus?: React.RefObject<HTMLElement>;
  /** Escape, a click beside the dialog, or the back gesture. */
  onClose: () => void;
  /** False while something runs that must not be interrupted. */
  canClose?: boolean;
  closeOnScrim?: boolean;
  /**
   * For dialogs that decide about the user's work. They may open while someone is typing, so everything
   * in the first moment is ignored, only Enter chooses the default, and a click beside does nothing.
   */
  onEnter?: () => void;
  /** The dialog itself, for a sheet that follows the finger. */
  frameRef?: React.MutableRefObject<HTMLDivElement | null>;
  children: React.ReactNode;
}

function tabStops(dialog: HTMLElement): HTMLElement[] {
  return [
    ...dialog.querySelectorAll<HTMLElement>('a[href], button, input, select, textarea, [tabindex]'),
  ].filter(
    (el) => el.tabIndex >= 0 && !(el as HTMLButtonElement).disabled && el.getClientRects().length > 0,
  );
}

/**
 * Frame of every dialog and sheet (DESIGN.md §8.5): takes the focus, keeps Tab inside, gives the focus
 * back, and closes only the topmost one. Render it only while the dialog is open.
 */
export function DialogShell(props: DialogShellProps): React.ReactElement {
  const dialogRef = useRef<HTMLDivElement>(null);
  const propsRef = useRef(props);
  propsRef.current = props;
  const readyAt = useRef(0);
  const pressedOnScrim = useRef(false);

  // A layout effect, so that nothing typed right after opening is lost
  useLayoutEffect(() => {
    const dialog = dialogRef.current!;
    const opener = document.activeElement;
    const { isTop, remove } = pushDialog();
    const removeLayer = backStack.addLayer(() => {
      const { onClose, canClose = true } = propsRef.current;
      if (canClose) onClose();
    });
    readyAt.current = performance.now() + (propsRef.current.onEnter ? IGNORE_INPUT_MS : 0);
    (propsRef.current.initialFocus?.current ?? dialog).focus({ preventScroll: true });

    const onKeyDown = (e: KeyboardEvent) => {
      if (!isTop() || isComposing(e)) return;
      const { onClose, onEnter, canClose = true } = propsRef.current;
      const early = performance.now() < readyAt.current;
      const onButton = e.target instanceof HTMLElement && e.target.closest('button') !== null;
      if (early) {
        /* ignored */
      } else if (e.key === 'Escape') {
        if (canClose) onClose();
      } else if (e.key === 'Tab') {
        const stops = tabStops(dialog);
        const next = nextTabStop(
          stops.length,
          stops.indexOf(document.activeElement as HTMLElement),
          e.shiftKey,
        );
        (stops[next] ?? dialog).focus();
      } else if (e.key === 'F6') {
        /* stay inside the dialog */
      } else if (onEnter && !onButton && (e.key === 'Enter' || e.key === ' ')) {
        if (e.key === 'Enter' && !e.repeat) onEnter();
      } else {
        return;
      }
      e.preventDefault();
      e.stopPropagation();
    };
    window.addEventListener('keydown', onKeyDown, true);

    return () => {
      window.removeEventListener('keydown', onKeyDown, true);
      remove();
      removeLayer();
      const active = document.activeElement;
      const focusIsFree = !active || active === document.body || dialog.contains(active);
      if (focusIsFree) {
        if (opener instanceof HTMLElement && opener.isConnected && opener !== document.body) {
          opener.focus({ preventScroll: true });
        } else {
          focusActiveMapView();
        }
      }
    };
  }, []);

  // The element with the focus may be gone, e.g. a search field replaced by a message
  useEffect(() => {
    if (document.activeElement === document.body) dialogRef.current?.focus({ preventScroll: true });
  });

  const { className, scrimClassName = '', role = 'dialog', onClose, onEnter, children } = props;
  const { canClose = true, closeOnScrim = !onEnter } = props;
  return (
    <div
      className={`mm-scrim ${scrimClassName}`}
      role="presentation"
      onPointerDown={(e) => {
        pressedOnScrim.current = e.target === e.currentTarget;
      }}
      onClickCapture={(e) => {
        if (performance.now() >= readyAt.current) return;
        e.preventDefault();
        e.stopPropagation();
      }}
      onClick={(e) => {
        // Marking text and letting go beside the dialog is not a click beside it
        const beside = e.target === e.currentTarget && pressedOnScrim.current;
        if (beside && closeOnScrim && canClose) onClose();
      }}
    >
      <div
        ref={(el) => {
          (dialogRef as React.MutableRefObject<HTMLDivElement | null>).current = el;
          if (props.frameRef) props.frameRef.current = el;
        }}
        tabIndex={-1}
        className={`${className} mm-glass--sheet`}
        role={role}
        aria-modal="true"
        aria-label={props.label}
        aria-labelledby={props.labelledBy}
        aria-describedby={props.describedBy}
      >
        {children}
      </div>
    </div>
  );
}
