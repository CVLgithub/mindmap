import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { PaperlessAddress } from '../paperlessAddress';

describe('the address of Paperless', () => {
  let answer: () => Promise<{ baseUrl: string }>;
  let asked: number;
  let address: PaperlessAddress;
  const settle = () => vi.advanceTimersByTimeAsync(0);

  beforeEach(() => {
    vi.useFakeTimers();
    asked = 0;
    answer = async () => ({ baseUrl: 'https://dokumente.example/paperless/' });
    address = new PaperlessAddress(() => {
      asked += 1;
      return answer();
    });
  });
  afterEach(() => void vi.useRealTimers());

  it('is unknown until the server says it, and asked for only once and only when needed', async () => {
    expect([address.get(), asked]).toEqual([null, 0]);
    const changed = vi.fn();
    address.subscribe(changed);
    address.subscribe(() => {});
    expect(address.get()).toBeNull();
    await settle();
    expect([address.get(), asked, changed.mock.calls.length]).toEqual(['https://dokumente.example/paperless', 1, 1]);
  });

  it.each(['javascript:alert(1)//', 'data:text/html,x', 'file:///etc', 'paperless.example', '', undefined])(
    'is never something else than a web address: %s',
    async (baseUrl) => {
      answer = async () => ({ baseUrl: baseUrl as string });
      address.subscribe(() => {});
      await settle();
      expect(address.get()).toBeNull();
    },
  );

  it('is asked for again after an outage, less and less often, and not if nobody needs it', async () => {
    answer = async () => Promise.reject(new Error('offline'));
    const leave = address.subscribe(() => {});
    await settle();
    await vi.advanceTimersByTimeAsync(5_000);
    expect(asked).toBe(2);
    await vi.advanceTimersByTimeAsync(5_000);
    expect(asked).toBe(2);
    leave();
    await vi.advanceTimersByTimeAsync(3_600_000);
    expect(asked).toBe(2);

    answer = async () => ({ baseUrl: 'http://192.0.2.7:8000' });
    address.subscribe(() => {});
    await settle();
    expect([address.get(), asked]).toEqual(['http://192.0.2.7:8000', 3]);
  });

  it('follows a newer answer', async () => {
    const changed = vi.fn();
    address.subscribe(changed);
    await settle();
    address.learn('https://neu.example');
    address.learn('https://neu.example/');
    expect([address.get(), changed.mock.calls.length]).toEqual(['https://neu.example', 2]);
  });
});
