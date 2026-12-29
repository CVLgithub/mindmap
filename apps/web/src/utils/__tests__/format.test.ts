import { describe, expect, it } from 'vitest';
import { anzahl, kuerzel } from '../format';

describe('kuerzel', () => {
  it('formats macOS shortcuts with standard modifier order', () => {
    expect(kuerzel('mod+alt+S', true)).toBe('⌥⌘S');
    expect(kuerzel('mod+shift+Z', true)).toBe('⇧⌘Z');
    expect(kuerzel('mod+Enter', true)).toBe('⌘↵');
    expect(kuerzel('mod+Left', true)).toBe('⌘←');
    expect(kuerzel('mod+K', true)).toBe('⌘K');
  });

  it('formats Windows/Linux shortcuts with German key names', () => {
    expect(kuerzel('mod+alt+S', false)).toBe('Strg+Alt+S');
    expect(kuerzel('mod+shift+Z', false)).toBe('Strg+Umschalt+Z');
    expect(kuerzel('mod+Enter', false)).toBe('Strg+Enter');
    expect(kuerzel('mod+Left', false)).toBe('Strg+←');
    expect(kuerzel('mod+K', false)).toBe('Strg+K');
  });
});

describe('anzahl', () => {
  it('uses singular for 1 and plural otherwise', () => {
    expect(anzahl(1, 'Anhang', 'Anhänge')).toBe('1 Anhang');
    expect(anzahl(0, 'Anhang', 'Anhänge')).toBe('0 Anhänge');
    expect(anzahl(3, 'Dokument', 'Dokumente')).toBe('3 Dokumente');
  });
});
