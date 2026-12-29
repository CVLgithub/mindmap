import { useSyncExternalStore } from 'react';

/**
 * The one condition for the touch layout, also for an iPhone held sideways. CSS follows through the
 * classes below, so scripts and styles never disagree.
 */
const MOBILE_QUERY = '(max-width: 767.98px), (pointer: coarse) and (max-height: 499.98px)';

const mobile = typeof window === 'undefined' ? null : window.matchMedia(MOBILE_QUERY);

if (mobile) {
  const root = document.documentElement;
  const update = () => {
    root.classList.toggle('mm-mobile', mobile.matches);
    root.classList.toggle('mm-desktop', !mobile.matches);
  };
  // First listener, so the classes have changed before React renders
  mobile.addEventListener('change', update);
  update();
}

function subscribe(onChange: () => void): () => void {
  mobile?.addEventListener('change', onChange);
  return () => mobile?.removeEventListener('change', onChange);
}

export const useIsMobile = (): boolean =>
  useSyncExternalStore(subscribe, () => mobile?.matches ?? false);

export interface SafeArea {
  top: number;
  right: number;
  bottom: number;
  left: number;
}

/** Notch, rounded corners and home indicator in pixels. */
export function safeArea(): SafeArea {
  const style = getComputedStyle(document.documentElement);
  const read = (side: string) => parseFloat(style.getPropertyValue(`--mm-safe-${side}`)) || 0;
  return { top: read('top'), right: read('right'), bottom: read('bottom'), left: read('left') };
}
