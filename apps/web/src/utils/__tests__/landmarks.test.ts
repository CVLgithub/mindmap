import { describe, expect, it } from 'vitest';
import { isMapShortcutTarget, nextLandmarkIndex } from '../landmarks';

describe('nextLandmarkIndex', () => {
  it('cycles forward and backward across regions', () => {
    expect(nextLandmarkIndex(5, -1, false)).toBe(0);
    expect(nextLandmarkIndex(5, -1, true)).toBe(4);
    expect(nextLandmarkIndex(5, 2, false)).toBe(3);
    expect(nextLandmarkIndex(5, 4, false)).toBe(0);
    expect(nextLandmarkIndex(5, 0, true)).toBe(4);
    expect(nextLandmarkIndex(0, 0, false)).toBe(-1);
  });
});

describe('isMapShortcutTarget', () => {
  it('allows null target when no DOM is present', () => {
    expect(isMapShortcutTarget(null)).toBe(true);
  });
});
