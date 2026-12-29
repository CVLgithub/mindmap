import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap } from '@mindmap/core';
import {
  ApiConflictError,
  ApiNetworkError,
  createMap,
  getMap,
  importMarkdown,
  saveMap,
} from '../client';

const doc = createMindmap({ id: 'm', title: 'Optik' });

/** Rejects like a real fetch as soon as the request is aborted. */
function untilAborted(init?: RequestInit): Promise<never> {
  return new Promise((_resolve, reject) => {
    init?.signal?.addEventListener('abort', () => reject(new DOMException('', 'AbortError')));
  });
}

describe('time limit of requests', () => {
  let fetchMock: ReturnType<typeof vi.fn>;

  beforeEach(() => {
    vi.useFakeTimers();
    fetchMock = vi.fn((_url: string, init?: RequestInit) => untilAborted(init));
    vi.stubGlobal('fetch', fetchMock);
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  /** Resolves with the seconds after which the request failed. */
  async function failsAfter(request: Promise<unknown>): Promise<{ seconds: number; error: unknown }> {
    const start = Date.now();
    let result: { seconds: number; error: unknown } | null = null;
    request.catch((error: unknown) => {
      result = { seconds: (Date.now() - start) / 1000, error };
    });
    for (let i = 0; i < 200 && !result; i++) await vi.advanceTimersByTimeAsync(1000);
    return result ?? { seconds: Infinity, error: null };
  }

  it('gives up loading and saving after about 15 s, as a network error', async () => {
    const load = await failsAfter(getMap('m'));
    expect(load.error).toBeInstanceOf(ApiNetworkError);
    expect(load.seconds).toBe(15);
    const save = await failsAfter(saveMap('m', doc, 1));
    expect(save.error).toBeInstanceOf(ApiNetworkError);
    expect(save.seconds).toBeLessThanOrEqual(16);
  });

  it('gives imports 90 s', async () => {
    expect((await failsAfter(importMarkdown('# A'))).seconds).toBe(90);
  });

  it('also covers an answer that stops half way', async () => {
    fetchMock.mockImplementation((_url: string, init?: RequestInit) =>
      Promise.resolve({ ok: true, status: 200, text: () => untilAborted(init) }),
    );
    const { seconds, error } = await failsAfter(getMap('m'));
    expect(error).toBeInstanceOf(ApiNetworkError);
    expect(seconds).toBe(15);
  });

  it('treats a connection lost while reading the answer as a network error', async () => {
    fetchMock.mockResolvedValue({
      ok: true,
      status: 200,
      text: () => Promise.reject(new TypeError('network error')),
    });
    await expect(getMap('m')).rejects.toBeInstanceOf(ApiNetworkError);
  });

  it('does not repeat creating a map, that would make duplicates', async () => {
    await failsAfter(createMap({ title: 'Neu' }));
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it('leaves no timer behind and still reports conflicts', async () => {
    fetchMock.mockResolvedValue(
      new Response(JSON.stringify({ error: 'conflict', serverMap: doc, serverRevision: 4 }), {
        status: 409,
      }),
    );
    await expect(saveMap('m', doc, 1)).rejects.toBeInstanceOf(ApiConflictError);
    expect(vi.getTimerCount()).toBe(0);
  });
});
