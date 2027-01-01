import { describe, expect, it } from 'vitest';
import { canResume } from '../resume';
import { pageOf, parseHashRoute } from '../routes';

const MINUTE = 60 * 1000;

describe('continuing in the last map', () => {
  it('only within 30 minutes', () => {
    const at = 1_000_000_000;
    expect(canResume(null, at)).toBe(false);
    expect(canResume({ mapId: 'a', at }, at + 29 * MINUTE)).toBe(true);
    expect(canResume({ mapId: 'a', at }, at + 30 * MINUTE)).toBe(false);
    // The clock was set back
    expect(canResume({ mapId: 'a', at }, at - MINUTE)).toBe(false);
  });
});

describe('addresses', () => {
  it('reads back what it wrote', () => {
    for (const mapId of ['kinematik', 'm-ab12', 'a b/ü']) {
      expect(parseHashRoute(pageOf('map', mapId))).toEqual({ view: 'map', mapId });
    }
    expect(parseHashRoute(pageOf('trash')).view).toBe('trash');
    expect(parseHashRoute(pageOf('home')).view).toBe('home');
    expect(parseHashRoute('').view).toBe('home');
  });

  it('opens the start page for an address that cannot be read', () => {
    for (const hash of ['#/map/50%', '#/map/%E0%A4%A', '#/map/']) {
      expect(parseHashRoute(hash)).toEqual({ view: 'home', mapId: null });
    }
  });
});
