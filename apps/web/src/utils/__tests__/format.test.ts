import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  anzahl,
  extractNoteLinks,
  formatDateTime,
  formatDay,
  formatNotePreview,
  formatRelativeTime,
  kuerzel,
} from '../format';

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

describe('days', () => {
  afterEach(() => void vi.useRealTimers());
  const at = (now: Date, then: Date) => {
    vi.useFakeTimers({ now });
    const iso = then.toISOString();
    return [formatRelativeTime(iso), formatDateTime(iso), formatDay(iso)];
  };

  it('counts calendar days, not hours', () => {
    const now = new Date(2026, 4, 20, 9, 0);
    expect(at(now, new Date(2026, 4, 20, 0, 30))).toEqual(['vor 8 Std.', 'heute, 00:30', 'Heute']);
    expect(at(now, new Date(2026, 4, 19, 22, 0))).toEqual(['gestern', 'gestern, 22:00', 'Gestern']);
    // Less than 48 hours ago, but the day before yesterday
    expect(at(now, new Date(2026, 4, 18, 23, 0))).toEqual(['vor 2 Tagen', '18.05.2026, 23:00', 'Montag, 18.05.2026']);
    expect(at(now, new Date(2026, 4, 10, 9, 0))[0]).toBe('10.05.2026');
  });

  it('knows yesterday around midnight and after the clocks were changed', () => {
    expect(at(new Date(2026, 2, 30, 0, 30), new Date(2026, 2, 29, 12, 0))).toEqual(['gestern', 'gestern, 12:00', 'Gestern']);
    expect(at(new Date(2026, 2, 30, 0, 30), new Date(2026, 2, 28, 23, 45))[1]).toBe('28.03.2026, 23:45');
    expect(at(new Date(2026, 9, 26, 0, 30), new Date(2026, 9, 25, 0, 10))[0]).toBe('gestern');
    expect(at(new Date(2026, 4, 20, 0, 10), new Date(2026, 4, 19, 23, 50))[0]).toBe('vor 20 Min.');
  });

  it('calls a time just ahead of this clock now', () => {
    expect(at(new Date(2026, 4, 20, 9, 0), new Date(2026, 4, 20, 9, 1))[0]).toBe('gerade eben');
  });
});
