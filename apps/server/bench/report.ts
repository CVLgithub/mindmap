import type { Comparison, Result } from './stats.js';
import type { Check, Run } from './scenarios.js';
import type { StockInfo } from './data.js';

export interface Meta {
  build: string;
  date: string;
  node: string;
  cpu: string;
  cores: string;
  fileSystem: string;
  budgetMs: number;
  /** Load of the whole computer over the last minute, before the run. */
  loadBefore: number;
}

export interface Report extends Run {
  meta: Meta;
  stocks: Record<string, StockInfo>;
}

const german = (value: number, digits = value >= 100 ? 0 : value >= 10 ? 1 : 2): string =>
  value.toLocaleString('de-DE', { minimumFractionDigits: digits, maximumFractionDigits: digits });

const size = (bytes: number | undefined): string =>
  bytes === undefined ? '' : bytes >= 1e6 ? `${german(bytes / 1e6)} MB` : bytes >= 1000 ? `${german(bytes / 1000)} kB` : `${bytes} B`;

const row = (cells: string[]): string => `| ${cells.join(' | ')} |`;

const times = (result: Result | undefined): string =>
  result ? `${german(result.p50)} / ${german(result.p95)} / ${german(result.max)}` : '–';

/** Runs of the same state next to each other. Size and memory are those of the last run. */
export function table(reports: Report[]): string {
  const last = reports.at(-1)!;
  const head = [
    'Messung',
    ...reports.map((_, i) => `Lauf ${i + 1}: p50 / p95 / max (ms)`),
    'n',
    'CPU je Anfrage (Mio. Takte)',
    'Takt (GHz)',
    'Antwort',
    'RSS danach / Spitze (MB)',
  ];
  return [
    row(head),
    row(head.map((_, i) => (i === 0 ? '---' : '---:'))),
    ...Object.entries(last.results).map(([id, result]) =>
      row([
        id,
        ...reports.map((report) => times(report.results[id])),
        reports.map((report) => report.results[id]?.n ?? 0).join(' / '),
        reports.map((report) => report.results[id]?.cycles).filter((cycles) => cycles !== undefined).map((cycles) => german(cycles)).join(' / '),
        reports.map((report) => report.results[id]?.ghz).filter((ghz) => ghz !== undefined).map((ghz) => german(ghz)).join(' / '),
        size(result.bytes) + (result.encoding && result.encoding !== '-' ? ` (${result.encoding})` : ''),
        result.rssMb === undefined ? '' : `${german(result.rssMb)} / ${german(result.peakMb ?? 0)}`,
      ]),
    ),
  ].join('\n');
}

const VERDICT = { better: '**besser**', worse: '**schlechter**', open: 'nicht belegt' };

export function comparisonTable(comparisons: Record<string, Comparison>): string {
  const head = ['Messung', 'alt: Median (Spanne)', 'neu: Median (Spanne)', 'Änderung', 'Urteil'];
  const side = (value: number, range: [number, number]) => `${german(value)} (${german(range[0])}–${german(range[1])})`;
  return [
    row(head),
    row(head.map((_, i) => (i === 0 || i === 4 ? '---' : '---:'))),
    ...Object.entries(comparisons).map(([id, c]) =>
      row([
        id,
        side(c.before, c.rangeBefore),
        side(c.after, c.rangeAfter),
        `${c.change > 0 ? '+' : ''}${german(c.change * 100, 1)} %`,
        VERDICT[c.verdict],
      ]),
    ),
  ].join('\n');
}

export const failed = (checks: Check[]): Check[] => checks.filter((check) => !check.ok);
