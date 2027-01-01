import { fileURLToPath } from 'node:url';

/** What `node --cpu-prof` writes. Times are in microseconds of the same clock as process.hrtime. */
export interface Profile {
  startTime: number;
  samples: number[];
  timeDeltas: number[];
  nodes: Array<{ id: number; callFrame: { functionName: string; url: string; lineNumber: number } }>;
}

export interface TopFunctions {
  /** Time in which the server did anything at all. */
  busyMs: number;
  functions: Array<{ name: string; share: string }>;
}

/** The functions in which the main thread itself spent most time, without what they call. */
export function topFunctions(profile: Profile, from: number, to: number, root: string, count = 5): TopFunctions {
  const names = new Map(
    profile.nodes.map(({ id, callFrame: { functionName, url, lineNumber } }) => {
      const file = url.startsWith('file:') ? fileURLToPath(url).replace(`${root}/`, '') : url;
      return [id, `${functionName || '(anonym)'}${file ? ` ${file}:${lineNumber + 1}` : ''}`];
    }),
  );
  const spent = new Map<string, number>();
  let busy = 0;
  let at = profile.startTime;
  profile.samples.forEach((id, i) => {
    at += profile.timeDeltas[i]!;
    const length = profile.timeDeltas[i + 1] ?? 0;
    const name = names.get(id)!;
    if (at < from || at > to || name === '(idle)' || name === '(root)') return;
    spent.set(name, (spent.get(name) ?? 0) + length);
    busy += length;
  });
  return {
    busyMs: Math.round(busy / 1000),
    functions: [...spent]
      .sort((a, b) => b[1] - a[1])
      .slice(0, count)
      .map(([name, time]) => ({ name, share: `${((time / busy) * 100).toFixed(1)} %` })),
  };
}
