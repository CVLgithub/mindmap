/** Size of the bar docked at the bottom of the canvas on desktop (DESIGN.md §6.3), same as in app.css. */
export const DOCK_BAR_WIDTH = 264;
export const DOCK_BAR_HEIGHT = 36;

const SHELL_GAP = 12;
const SIDEBAR_WIDTH = 240;
const INSPECTOR_WIDTH = 320;

export interface DockPlacement {
  /** Center of the bar in window coordinates. */
  centerX: number;
  /** Widest centered area above the bar that touches neither sidebar nor inspector. */
  maxWidth: number;
  /** The window is too narrow for bar and inspector side by side: the inspector ends above the bar. */
  inspectorAbove: boolean;
}

/**
 * The bar stays in the middle of the window and only gives way as far as sidebar and inspector need, so
 * opening them does not move it unless they would touch.
 */
export function placeDock(
  windowWidth: number,
  sidebarOpen: boolean,
  inspectorOpen: boolean,
): DockPlacement {
  const half = DOCK_BAR_WIDTH / 2;
  const left = SHELL_GAP + (sidebarOpen ? SIDEBAR_WIDTH + SHELL_GAP : 0);
  const fullRight = windowWidth - SHELL_GAP;
  const besideInspector = fullRight - INSPECTOR_WIDTH - SHELL_GAP;
  const inspectorAbove = inspectorOpen && besideInspector - left < DOCK_BAR_WIDTH;
  const right = inspectorOpen && !inspectorAbove ? besideInspector : fullRight;
  const centerX = Math.max(left + half, Math.min(windowWidth / 2, right - half));
  return {
    centerX,
    maxWidth: 2 * Math.min(centerX - left, right - centerX),
    inspectorAbove,
  };
}
