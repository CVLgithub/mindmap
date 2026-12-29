const DOUBLE_TAP_MS = 400;

/** For a tap that shows another page at once: the second tap of a double tap would hit something there. */
export function ignoreSecondTap(): void {
  const types = ['pointerdown', 'mousedown', 'click', 'dblclick'];
  const swallow = (e: Event) => {
    e.preventDefault();
    e.stopPropagation();
  };
  // Not before the current event has ended
  window.setTimeout(() => {
    for (const type of types) window.addEventListener(type, swallow, true);
  });
  window.setTimeout(() => {
    for (const type of types) window.removeEventListener(type, swallow, true);
  }, DOUBLE_TAP_MS);
}
