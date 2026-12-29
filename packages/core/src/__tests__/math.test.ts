import { describe, expect, it } from 'vitest';
import {
  PHYSICS_FORMULA_SNIPPETS,
  estimateNodeSize,
  hasMath,
  parseMathSegments,
} from '../index.js';

describe('Math segment parser & formula snippets', () => {
  it('parses inline math, display math (single & multi-line), and plain text', () => {
    const input = 'Energie: $E = mc^2$ und\n$$\n\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}\n$$\nEnde.';
    const segments = parseMathSegments(input);

    expect(segments).toEqual([
      { type: 'text', content: 'Energie: ', raw: 'Energie: ' },
      { type: 'inline-math', content: 'E = mc^2', raw: '$E = mc^2$' },
      { type: 'text', content: ' und\n', raw: ' und\n' },
      {
        type: 'display-math',
        content: '\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}',
        raw: '$$\n\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}\n$$',
      },
      { type: 'text', content: '\nEnde.', raw: '\nEnde.' },
    ]);
    expect(hasMath(input)).toBe(true);
  });

  it('keeps escaped \\$ as literal dollar sign outside and inside formulas', () => {
    const escaped = 'Kosten: 5\\$ bis 10\\$ (keine Formel)';
    expect(hasMath(escaped)).toBe(false);
    expect(parseMathSegments(escaped)).toEqual([
      {
        type: 'text',
        content: 'Kosten: 5$ bis 10$ (keine Formel)',
        raw: 'Kosten: 5\\$ bis 10\\$ (keine Formel)',
      },
    ]);

    const mixed = 'Preis 5\\$ und Formel $a + b$';
    expect(hasMath(mixed)).toBe(true);
    expect(parseMathSegments(mixed)).toEqual([
      { type: 'text', content: 'Preis 5$ und Formel ', raw: 'Preis 5\\$ und Formel ' },
      { type: 'inline-math', content: 'a + b', raw: '$a + b$' },
    ]);
  });

  it('safely degrades broken or unterminated delimiters without throwing', () => {
    expect(parseMathSegments('')).toEqual([]);
    expect(parseMathSegments('Nur ein $ ohne Ende')).toEqual([
      { type: 'text', content: 'Nur ein $ ohne Ende', raw: 'Nur ein $ ohne Ende' },
    ]);
    expect(parseMathSegments('Offenes $$ ohne Abschluss')).toEqual([
      { type: 'text', content: 'Offenes $$ ohne Abschluss', raw: 'Offenes $$ ohne Abschluss' },
    ]);
    expect(parseMathSegments('Zeilenumbruch $a +\nb$ bricht ab')).toEqual([
      {
        type: 'text',
        content: 'Zeilenumbruch $a +\nb$ bricht ab',
        raw: 'Zeilenumbruch $a +\nb$ bricht ab',
      },
    ]);
    expect(parseMathSegments('Leer $$$$ hier')).toEqual([
      { type: 'text', content: 'Leer $$$$ hier', raw: 'Leer $$$$ hier' },
    ]);
    expect(hasMath('Nur ein $ ohne Ende')).toBe(false);
    expect(hasMath('Offenes $$ ohne Abschluss')).toBe(false);
  });

  it('exports a complete physics formula snippet catalog with all required groups', () => {
    const ids = new Set(PHYSICS_FORMULA_SNIPPETS.map((s) => s.id));
    for (const requiredId of [
      'frac',
      'sqrt',
      'sup',
      'sub',
      'int',
      'sum',
      'vec',
      'partial',
      'alpha',
      'beta',
      'gamma',
      'Delta',
      'theta',
      'lambda',
      'mu',
      'pi',
      'rho',
      'sigma',
      'varphi',
      'omega',
      'Omega',
      'pm',
      'cdot',
      'rightarrow',
      'infty',
    ]) {
      expect(ids.has(requiredId)).toBe(true);
    }

    const groups = new Set(PHYSICS_FORMULA_SNIPPETS.map((s) => s.group));
    expect(groups).toEqual(new Set(['structure', 'calculus', 'greek']));
  });

  it('reserves extra height in estimateNodeSize for tall formulas and display math', () => {
    const plain = estimateNodeSize({
      text: 'Newton',
      parentId: 'root',
      task: null,
      attachments: [],
      paperlessLinks: [],
    });
    const tallInline = estimateNodeSize({
      text: 'Kraft $F = \\frac{dp}{dt}$',
      parentId: 'root',
      task: null,
      attachments: [],
      paperlessLinks: [],
    });
    const displayBlock = estimateNodeSize({
      text: '$$\\int_a^b f(x)\\,dx$$',
      parentId: 'root',
      task: null,
      attachments: [],
      paperlessLinks: [],
    });

    expect(tallInline.height).toBeGreaterThan(plain.height);
    expect(displayBlock.height).toBeGreaterThan(tallInline.height);
  });
});
