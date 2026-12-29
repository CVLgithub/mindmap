import { describe, expect, it } from 'vitest';
import { parseSvgStrokes, serializeStrokesToSvg, type SketchStroke } from '../sketch';

const strokes: SketchStroke[] = [
  { id: 's-1', color: '#1c1c1e', width: 4.5, points: [{ x: 10, y: 20 }, { x: 30.5, y: 40 }, { x: 50, y: 60 }] },
  { id: 's-2', color: '#ad3338', width: 8, points: [{ x: 5, y: 5 }] },
];

describe('sketch files', () => {
  it('reads back what it has written, also an empty drawing', () => {
    expect(parseSvgStrokes(serializeStrokesToSvg(strokes))).toEqual(strokes);
    expect(parseSvgStrokes(serializeStrokesToSvg([]))).toEqual([]);
  });

  it('reads drawings of the macOS app', () => {
    // As written by SketchSVGCodec.encodeSVG in SketchAndLightboxSheets.swift
    const svg = `<svg viewBox="0 0 800 520" width="800" height="520" xmlns="http://www.w3.org/2000/svg">
  <rect width="100%" height="100%" fill="#ffffff"/>
  <path data-stroke-id="s_1" data-color="#2c5fb3" data-width="2.5" data-points="1.0,2.0 3.0,4.0" d="M 1.0 2.0 L 3.0 4.0" fill="none" stroke="#2c5fb3" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/>
</svg>
`;
    expect(parseSvgStrokes(svg)).toEqual([
      { id: 's_1', color: '#2c5fb3', width: 2.5, points: [{ x: 1, y: 2 }, { x: 3, y: 4 }] },
    ]);
  });

  it('refuses everything that saving would destroy', () => {
    const own = serializeStrokesToSvg(strokes);
    for (const foreign of [
      '<svg viewBox="0 0 10 10"><circle cx="5" cy="5" r="4"/></svg>',
      '<svg><path d="M0 0 L10 10"/></svg>',
      own.replace('</svg>', '<text x="1" y="1">Kraft</text></svg>'),
      '<!doctype html><title>Anmelden</title>',
      '',
    ]) {
      expect(parseSvgStrokes(foreign), foreign.slice(0, 40)).toBeNull();
    }
  });
});
