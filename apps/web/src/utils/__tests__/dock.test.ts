import { describe, expect, it } from 'vitest';
import { DOCK_BAR_WIDTH, placeDock } from '../dock';

describe('placeDock', () => {
  it('stays in the middle of the window whether sidebar and inspector are open or not', () => {
    for (const sidebar of [true, false]) {
      for (const inspector of [true, false]) {
        expect(placeDock(1280, sidebar, inspector)).toMatchObject({
          centerX: 640,
          inspectorAbove: false,
        });
      }
    }
  });

  it('never touches sidebar or inspector at any width', () => {
    for (let width = 768; width <= 1600; width += 8) {
      const { centerX, maxWidth, inspectorAbove } = placeDock(width, true, true);
      expect(centerX - DOCK_BAR_WIDTH / 2).toBeGreaterThanOrEqual(12 + 240 + 12);
      expect(maxWidth).toBeGreaterThanOrEqual(DOCK_BAR_WIDTH);
      const right = inspectorAbove ? width - 12 : width - 12 - 320 - 12;
      expect(centerX + DOCK_BAR_WIDTH / 2).toBeLessThanOrEqual(right);
    }
    expect(placeDock(768, true, true).inspectorAbove).toBe(true);
  });
});
