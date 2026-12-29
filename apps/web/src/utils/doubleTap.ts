const DOUBLE_TAP_MS = 400;
const DOUBLE_TAP_PX = 30;

/**
 * For a tap that shows another page at once: the second tap of a double tap would hit something there.
 * Call it in the handler of the tap.
 */
export function ignoreSecondTap(): void {
  const first = window.event;
  if (!(first instanceof MouseEvent)) return;
  const { clientX, clientY } = first;
  const swallow = (e: Event) => {
    const { clientX: x, clientY: y } = e as MouseEvent;
    if (e === first || Math.hypot(x - clientX, y - clientY) > DOUBLE_TAP_PX) return;
    e.preventDefault();
    e.stopPropagation();
  };
  const types = ['pointerdown', 'mousedown', 'click', 'dblclick'];
  for (const type of types) window.addEventListener(type, swallow, true);
  window.setTimeout(() => {
    for (const type of types) window.removeEventListener(type, swallow, true);
  }, DOUBLE_TAP_MS);
}
