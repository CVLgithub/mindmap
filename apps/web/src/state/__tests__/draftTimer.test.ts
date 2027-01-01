import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { DraftTimer } from '../draftTimer';

describe('DraftTimer', () => {
  beforeEach(() => void vi.useFakeTimers());
  afterEach(() => void vi.useRealTimers());

  it('stores after a pause, and once a second while typing goes on', () => {
    const timer = new DraftTimer();
    const save = vi.fn();
    timer.later('a', save);
    vi.advanceTimersByTime(299);
    expect(save).not.toHaveBeenCalled();
    vi.advanceTimersByTime(1);
    expect(save).toHaveBeenCalledTimes(1);

    save.mockClear();
    for (let i = 0; i < 50; i++) {
      timer.later('a', save);
      vi.advanceTimersByTime(100);
    }
    vi.advanceTimersByTime(1000);
    expect(save.mock.calls.length).toBeGreaterThanOrEqual(4);
    expect(save.mock.calls.length).toBeLessThanOrEqual(6);
  });

  it('stores the field before when another one is opened, and nothing after the end', () => {
    const timer = new DraftTimer();
    const first = vi.fn();
    const second = vi.fn();
    timer.later('a', first);
    timer.later('b', second);
    expect(first).toHaveBeenCalledTimes(1);
    timer.cancel();
    vi.advanceTimersByTime(5000);
    expect(second).not.toHaveBeenCalled();
    timer.saveNow();
    expect(second).not.toHaveBeenCalled();
  });
});
