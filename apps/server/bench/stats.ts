/** Numbers of one scenario. Times in milliseconds, sizes in bytes unless the name says otherwise. */
export interface Result {
  n: number;
  p50: number;
  p95: number;
  max: number;
  /** CPU time of the server process per request, all threads. */
  cpuMs?: number;
  /** Mean clock rate during the scenario. */
  ghz?: number;
  /** CPU time times clock rate, in millions: what the work costs, no matter how hot the computer is. */
  cycles?: number;
  /** Size of the last answer as sent, compressed or not. */
  bytes?: number;
  encoding?: string;
  rssMb?: number;
  /** Highest memory use during this scenario. */
  peakMb?: number;
  [extra: string]: number | string | undefined;
}

export function percentile(values: number[], p: number): number {
  const sorted = [...values].sort((a, b) => a - b);
  return sorted[Math.max(0, Math.ceil(p * sorted.length) - 1)] ?? NaN;
}

export function median(values: number[]): number {
  const sorted = [...values].sort((a, b) => a - b);
  const middle = sorted.length >> 1;
  return sorted.length % 2 ? sorted[middle]! : (sorted[middle - 1]! + sorted[middle]!) / 2;
}

const round = (value: number): number => Math.round(value * 100) / 100;

export function summarize(times: number[]): Pick<Result, 'n' | 'p50' | 'p95' | 'max'> {
  return {
    n: times.length,
    p50: round(percentile(times, 0.5)),
    p95: round(percentile(times, 0.95)),
    max: round(Math.max(...times)),
  };
}

export function cpuCost(cpuMs: number, count: number, ghz: number | undefined): Pick<Result, 'cpuMs' | 'ghz' | 'cycles'> {
  const each = cpuMs / count;
  return ghz === undefined ? { cpuMs: round(each) } : { cpuMs: round(each), ghz, cycles: round(each * ghz) };
}

/** From this many rounds on, a comparison can prove anything at all. */
export const MIN_ROUNDS = 6;
const MIN_CHANGE = 0.05;
const MAX_CHANCE = 0.05;

export interface Comparison {
  before: number;
  after: number;
  /** -0.5 means half of before. */
  change: number;
  rangeBefore: [number, number];
  rangeAfter: [number, number];
  verdict: 'better' | 'worse' | 'open';
}

/** Probability of a split at least this uneven if both sides were the same (two-sided sign test). */
export function signTest(wins: number, losses: number): number {
  const n = wins + losses;
  let tail = 0;
  let ways = 1;
  for (let k = 0; k <= Math.min(wins, losses); k++) {
    tail += ways;
    ways = (ways * (n - k)) / (k + 1);
  }
  return Math.min(1, (2 * tail) / 2 ** n);
}

/**
 * The two sides of one round ran right after each other, so they are compared pair by pair. A difference
 * counts as proven if all of this is true, otherwise the answer is "open":
 * at least MIN_ROUNDS rounds, the medians differ by at least 5 % and by at least `floor`, and the sign
 * test over the rounds says less than 5 % chance (6 of 6, 7 of 7, 8 of 8, 8 of 9, 9 of 10 ...).
 * Smaller is better for everything that is measured here.
 */
export function compare(before: number[], after: number[], floor: number): Comparison {
  const a = median(before);
  const b = median(after);
  const pairs = before.slice(0, after.length).map((value, i) => after[i]! - value);
  const wins = pairs.filter((difference) => difference < 0).length;
  const losses = pairs.filter((difference) => difference > 0).length;
  const proven =
    pairs.length >= MIN_ROUNDS &&
    Math.abs(b - a) >= Math.max(floor, a * MIN_CHANGE) &&
    signTest(wins, losses) < MAX_CHANCE &&
    b < a === wins > losses;
  return {
    before: a,
    after: b,
    change: a === 0 ? 0 : b / a - 1,
    rangeBefore: [Math.min(...before), Math.max(...before)],
    rangeAfter: [Math.min(...after), Math.max(...after)],
    verdict: !proven ? 'open' : b < a ? 'better' : 'worse',
  };
}
