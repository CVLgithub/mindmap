import { describe, expect, it } from 'vitest';
import { atMost } from '../limit';

const turn = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('atMost', () => {
  it('starts in order, never more than allowed, and goes on after an error', async () => {
    const limited = atMost(3);
    const started: number[] = [];
    const end: Array<(error?: Error) => void> = [];
    const results = Array.from({ length: 7 }, (_, i) =>
      limited(
        () =>
          new Promise<number>((resolve, reject) => {
            started.push(i);
            end[i] = (error) => (error ? reject(error) : resolve(i));
          }),
      ).catch((error: Error) => error.message),
    );
    await turn();
    expect(started).toEqual([0, 1, 2]);
    end[1]!(new Error('kaputt'));
    await turn();
    expect(started).toEqual([0, 1, 2, 3]);
    end[0]!();
    end[3]!();
    await turn();
    expect(started).toEqual([0, 1, 2, 3, 4, 5]);
    for (const i of [2, 4, 5]) end[i]!();
    await turn();
    end[6]!();
    expect(await Promise.all(results)).toEqual([0, 'kaputt', 2, 3, 4, 5, 6]);

    // All places are free again
    for (let i = 7; i < 11; i++) {
      void limited(() => {
        started.push(i);
        return new Promise(() => {});
      });
    }
    await turn();
    expect(started.slice(7)).toEqual([7, 8, 9]);
  });
});
