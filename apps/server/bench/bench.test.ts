import { describe, expect, it } from 'vitest';
import { validateDocument } from '@mindmap/core';
import { versionsToDelete } from '../src/history.js';
import { fullHistory, makeImage, makeMap, seeded } from './data.js';
import { topFunctions } from './profile.js';
import { compare, median, percentile, signTest } from './stats.js';

describe('Messwerte', () => {
  it('Median und Perzentile', () => {
    expect(median([3, 1, 2])).toBe(2);
    expect(median([4, 1, 2, 3])).toBe(2.5);
    const values = Array.from({ length: 100 }, (_, i) => 100 - i);
    expect(percentile(values, 0.5)).toBe(50);
    expect(percentile(values, 0.95)).toBe(95);
  });

  it('Vorzeichentest', () => {
    expect(signTest(6, 0)).toBeCloseTo(2 / 64);
    expect(signTest(5, 0)).toBeCloseTo(2 / 32);
    expect(signTest(8, 1)).toBeCloseTo((2 * 10) / 512);
    expect(signTest(3, 3)).toBe(1);
  });

  it('belegt nur große, durchgehende Unterschiede aus genug Runden', () => {
    const before = [100, 110, 104, 98, 102, 101];
    const half = before.map((value) => value / 2);
    expect(compare(before, half, 0.1).verdict).toBe('better');
    expect(compare(half, before, 0.1).verdict).toBe('worse');
    expect(compare(before.slice(1), half.slice(1), 0.1).verdict).toBe('open');
    expect(compare(before, before.map((value) => value * 0.97), 0.1).verdict).toBe('open');
    expect(compare(before, [...half.slice(1), 300], 0.1).verdict).toBe('open');
    expect(compare([0.1, 0.1, 0.1, 0.1, 0.1, 0.1], [0.05, 0.05, 0.05, 0.05, 0.05, 0.05], 0.1).verdict).toBe('open');
    expect(compare(before, before, 0).verdict).toBe('open');
  });

  it('zählt im CPU-Profil nur den gewünschten Zeitraum und nie Leerlauf', () => {
    const frame = (functionName: string) => ({ functionName, url: '', lineNumber: -1 });
    const profile = {
      startTime: 1000,
      nodes: [{ id: 1, callFrame: frame('frueher') }, { id: 2, callFrame: frame('arbeit') }, { id: 3, callFrame: frame('(idle)') }],
      samples: [1, 2, 3, 2],
      timeDeltas: [0, 1000, 3000, 1000],
    };
    expect(topFunctions(profile, 1500, 9000, '/x')).toEqual({ busyMs: 3, functions: [{ name: 'arbeit', share: '100.0 %' }] });
  });
});

describe('Testdaten', () => {
  it('sind gültig, haben die verlangte Größe und sind jedes Mal gleich', () => {
    for (const count of [1, 50, 1000]) {
      const map = makeMap(seeded(7), 'karte', count, 0);
      expect(validateDocument(map)).toEqual({ valid: true, errors: [] });
      expect(Object.keys(map.nodes)).toHaveLength(count);
      expect(makeMap(seeded(7), 'karte', count, 0)).toEqual(map);
    }
    expect(makeImage(seeded(7), 1001)).toHaveLength(1001);
    expect(makeImage(seeded(7), 1001).equals(makeImage(seeded(7), 1001))).toBe(true);
  });

  it('enthalten einen vollen Verlauf, von dem der Server fast nichts ausdünnt', () => {
    const now = Date.UTC(2026, 5, 15, 13, 47, 12);
    const versions = fullHistory(now).map((version, i) => ({ id: String(i), revision: i, seq: 0, ...version }));
    expect(versions.length).toBeGreaterThan(85);
    expect(versionsToDelete(versions, now).length).toBeLessThan(3);
  });
});
