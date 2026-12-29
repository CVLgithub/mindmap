import { describe, expect, it } from 'vitest';
import { anzahl, extractNoteLinks, formatNotePreview, kuerzel } from '../format';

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

describe('extractNoteLinks', () => {
  it('extracts unique http(s) URLs and trims trailing punctuation', () => {
    const text =
      'Siehe https://example.org/kraft. Und (https://de.wikipedia.org/wiki/Kraft_(Physik)) sowie https://example.org/kraft!';
    expect(extractNoteLinks(text)).toEqual([
      'https://example.org/kraft',
      'https://de.wikipedia.org/wiki/Kraft_(Physik)',
    ]);
  });

  it('ignores non-http protocols and empty notes', () => {
    expect(extractNoteLinks('')).toEqual([]);
    expect(extractNoteLinks('javascript:alert(1) ftp://example.org')).toEqual([]);
  });
});

describe('formatNotePreview', () => {
  it('limits lines and characters with an ellipsis', () => {
    expect(formatNotePreview('Zeile 1\nZeile 2')).toBe('Zeile 1\nZeile 2');
    expect(formatNotePreview('Z1\nZ2\nZ3\nZ4')).toBe('Z1\nZ2\nZ3…');
    expect(formatNotePreview('a'.repeat(200), 3, 20)).toBe(`${'a'.repeat(20)}…`);
  });
});
