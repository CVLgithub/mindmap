/**
 * Keyboard landmark navigation (F6 / Shift+F6) and map shortcut focus gating (S7-02).
 */

const LANDMARK_SELECTORS = [
  '.mm-sidebar.is-open',
  '.mm-desktop-topbar, .mm-mobile-topbar',
  '.mm-canvas, .mm-outline-page',
  '.mm-ctxbar, .mm-mobile-actionbar:not(.is-hidden)',
  '.mm-inspector.is-open',
] as const;

const FOCUSABLE_SELECTOR =
  'button:not([disabled]), a[href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

export function nextLandmarkIndex(count: number, currentIndex: number, reverse: boolean): number {
  if (count <= 0) return -1;
  if (currentIndex < 0) return reverse ? count - 1 : 0;
  return (currentIndex + (reverse ? -1 : 1) + count) % count;
}

/**
 * Node shortcuts (Tab, Enter, Space, Arrows, Delete, 0-8, typing) apply only when focus is on
 * the map/outline container itself (or body), never when a toolbar, sidebar, inspector, or row
 * button has keyboard focus (S7-02).
 */
export function isMapShortcutTarget(target: EventTarget | null): boolean {
  if (!target || !(target instanceof Element)) return true;
  if (target === document.body || target === document.documentElement) return true;
  if (target.closest('button, a, input, textarea, select, [role^="menuitem"]')) return false;
  return target.closest('.mm-canvas, .mm-outline-page') !== null;
}

export function focusActiveMapView(): boolean {
  const el = document.querySelector<HTMLElement>('.mm-canvas, .mm-outline-page');
  if (!el || el.getClientRects().length === 0) return false;
  el.focus({ preventScroll: true });
  return true;
}

function isVisibleElement(el: HTMLElement): boolean {
  if (el.getClientRects().length === 0) return false;
  const style = window.getComputedStyle(el);
  return style.visibility !== 'hidden' && style.display !== 'none';
}

function firstFocusableIn(region: HTMLElement): HTMLElement | null {
  if (region.matches('.mm-canvas, .mm-outline-page')) return region;
  const candidates = region.querySelectorAll<HTMLElement>(FOCUSABLE_SELECTOR);
  for (const el of candidates) {
    if (isVisibleElement(el)) return el;
  }
  return region.tabIndex >= 0 ? region : null;
}

/** Cycles keyboard focus through the visible desktop/mobile regions (F6 / Shift+F6). */
export function cycleLandmark(reverse: boolean): boolean {
  const regions: HTMLElement[] = [];
  for (const selector of LANDMARK_SELECTORS) {
    const el = document.querySelector<HTMLElement>(selector);
    if (el && isVisibleElement(el) && firstFocusableIn(el)) {
      regions.push(el);
    }
  }
  if (regions.length === 0) return false;

  const active = document.activeElement;
  const currentIndex =
    active instanceof Element ? regions.findIndex((region) => region.contains(active)) : -1;
  const targetRegion = regions[nextLandmarkIndex(regions.length, currentIndex, reverse)];
  const focusTarget = targetRegion ? firstFocusableIn(targetRegion) : null;
  if (!focusTarget) return false;
  focusTarget.focus({ preventScroll: true });
  return true;
}
