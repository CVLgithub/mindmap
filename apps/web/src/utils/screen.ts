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

export const isMobileLayout = (): boolean => mobile?.matches ?? false;

export const useIsMobile = (): boolean => useSyncExternalStore(subscribe, isMobileLayout);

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

/** An iPhone held sideways. Same limit as in app.css. */
export const isLowScreen = (): boolean => window.innerHeight < 500;

/** Lower edge of what can be seen: the top of the on-screen keyboard while it is open. */
export function visibleBottom(): number {
  const vv = window.visualViewport;
  return vv ? vv.offsetTop + vv.height : window.innerHeight;
}

/** Everything smaller is a browser bar, not a keyboard. */
export const isKeyboardOpen = (): boolean => window.innerHeight - visibleBottom() > 80;

/** Calls back when the keyboard opens, closes or changes its height. Returns a function to stop. */
export function watchVisibleArea(onChange: () => void): () => void {
  const vv = window.visualViewport;
  vv?.addEventListener('resize', onChange);
  vv?.addEventListener('scroll', onChange);
  window.addEventListener('resize', onChange);
  return () => {
    vv?.removeEventListener('resize', onChange);
    vv?.removeEventListener('scroll', onChange);
    window.removeEventListener('resize', onChange);
  };
}

if (mobile) {
  const update = () => {
    const { style } = document.documentElement;
    style.setProperty('--vv-bottom', `${visibleBottom()}px`);
    style.setProperty('--mm-keyboard', isKeyboardOpen() ? `${window.innerHeight - visibleBottom()}px` : '0px');
  };
  watchVisibleArea(update);
  update();
}
