import React, { useEffect, useState } from 'react';

export interface ToastItem {
  id: number;
  message: string;
  actionLabel?: string;
  onAction?: () => void;
  persistent?: boolean;
}

interface ToastProps {
  toast: ToastItem | null;
  onDismiss: () => void;
  aboveActionBar?: boolean;
}

export function Toast({
  toast,
  onDismiss,
  aboveActionBar,
}: ToastProps): React.ReactElement | null {
  const [paused, setPaused] = useState(false);

  useEffect(() => {
    if (!toast || toast.persistent || paused) return;
    const duration = toast.actionLabel ? 5000 : 4000;
    const timer = window.setTimeout(() => {
      onDismiss();
    }, duration);
    return () => window.clearTimeout(timer);
  }, [toast, paused, onDismiss]);

  if (!toast) return null;

  return (
    <div
      className={`mm-toast mm-glass${aboveActionBar ? ' mm-toast--above-bar' : ''}`}
      role="status"
      aria-live="polite"
      // A finger does not leave again, the message would stay
      onPointerEnter={(e) => e.pointerType === 'mouse' && setPaused(true)}
      onPointerLeave={(e) => e.pointerType === 'mouse' && setPaused(false)}
      onFocus={() => setPaused(true)}
      onBlur={() => setPaused(false)}
    >
      <span className="mm-toast-text">{toast.message}</span>
      {toast.actionLabel && toast.onAction && (
        <button
          type="button"
          className="mm-toast-action"
          onClick={() => {
            toast.onAction?.();
            onDismiss();
          }}
        >
          {toast.actionLabel}
        </button>
      )}
    </div>
  );
}
