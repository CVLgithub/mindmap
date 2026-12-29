import { describe, expect, it } from 'vitest';
import { SpaceTap } from '../spaceTap';

describe('SpaceTap', () => {
  it('starts editing on release, not on press', () => {
    const tap = new SpaceTap();
    tap.press('a', false);
    expect(tap.release()).toBe('a');
    expect(tap.release()).toBeNull();
  });

  it('ignores key repeats while held', () => {
    const tap = new SpaceTap();
    tap.press('a', false);
    tap.press('a', true);
    expect(tap.release()).toBe('a');
    tap.press('a', true);
    expect(tap.release()).toBeNull();
  });

  it('is no tap once the pointer was pressed, even if repeats follow', () => {
    const tap = new SpaceTap();
    tap.press('a', false);
    tap.cancel();
    tap.press('a', true);
    expect(tap.release()).toBeNull();
  });
});
