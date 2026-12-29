import { describe, expect, it } from 'vitest';
import { isDialogOpen, nextTabStop, pushDialog } from '../dialogStack';

describe('dialogStack', () => {
  it('only the topmost dialog reacts, also if one below closes first', () => {
    const sketch = pushDialog();
    const question = pushDialog();
    expect([sketch.isTop(), question.isTop()]).toEqual([false, true]);
    sketch.remove();
    expect(question.isTop()).toBe(true);
    question.remove();
    question.remove();
    expect(isDialogOpen()).toBe(false);
  });

  it('Tab circles in both directions', () => {
    expect(nextTabStop(3, 2, false)).toBe(0);
    expect(nextTabStop(3, 0, true)).toBe(2);
    expect(nextTabStop(3, 0, false)).toBe(1);
    expect(nextTabStop(3, -1, false)).toBe(0);
    expect(nextTabStop(3, -1, true)).toBe(2);
    expect(nextTabStop(0, -1, false)).toBe(-1);
  });
});
