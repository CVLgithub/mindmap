export type MathSegmentType = 'text' | 'inline-math' | 'display-math';

export interface MathSegment {
  type: MathSegmentType;
  content: string;
  raw: string;
}

export type FormulaSnippetGroup = 'structure' | 'calculus' | 'greek';

export interface FormulaSnippet {
  id: string;
  label: string;
  preview: string;
  latex: string;
  cursorOffset?: number;
  group: FormulaSnippetGroup;
}

export const PHYSICS_FORMULA_SNIPPETS: readonly FormulaSnippet[] = Object.freeze([
  // Structure
  {
    id: 'frac',
    label: 'Bruch',
    preview: 'a/b',
    latex: '\\frac{a}{b}',
    cursorOffset: 6,
    group: 'structure',
  },
  {
    id: 'sqrt',
    label: 'Wurzel',
    preview: '√x',
    latex: '\\sqrt{x}',
    cursorOffset: 6,
    group: 'structure',
  },
  {
    id: 'sup',
    label: 'Hoch',
    preview: 'x²',
    latex: '^{2}',
    cursorOffset: 2,
    group: 'structure',
  },
  {
    id: 'sub',
    label: 'Tief',
    preview: 'xᵢ',
    latex: '_{i}',
    cursorOffset: 2,
    group: 'structure',
  },
  {
    id: 'vec',
    label: 'Vektorpfeil',
    preview: 'v⃗',
    latex: '\\vec{v}',
    cursorOffset: 5,
    group: 'structure',
  },
  {
    id: 'pm',
    label: 'Plus-Minus',
    preview: '±',
    latex: '\\pm',
    cursorOffset: 3,
    group: 'structure',
  },
  {
    id: 'cdot',
    label: 'Malpunkt',
    preview: '·',
    latex: '\\cdot',
    cursorOffset: 5,
    group: 'structure',
  },
  {
    id: 'rightarrow',
    label: 'Pfeil',
    preview: '→',
    latex: '\\rightarrow',
    cursorOffset: 11,
    group: 'structure',
  },
  {
    id: 'infty',
    label: 'Unendlich',
    preview: '∞',
    latex: '\\infty',
    cursorOffset: 6,
    group: 'structure',
  },
  // Calculus
  {
    id: 'int',
    label: 'Integral',
    preview: '∫',
    latex: '\\int_{a}^{b} \\, dx',
    cursorOffset: 6,
    group: 'calculus',
  },
  {
    id: 'sum',
    label: 'Summe',
    preview: '∑',
    latex: '\\sum_{i=1}^{n}',
    cursorOffset: 6,
    group: 'calculus',
  },
  {
    id: 'partial',
    label: 'Partielle Ableitung',
    preview: '∂/∂x',
    latex: '\\frac{\\partial}{\\partial x}',
    cursorOffset: 16,
    group: 'calculus',
  },
  // Greek
  { id: 'alpha', label: 'Alpha', preview: 'α', latex: '\\alpha', group: 'greek' },
  { id: 'beta', label: 'Beta', preview: 'β', latex: '\\beta', group: 'greek' },
  { id: 'gamma', label: 'Gamma', preview: 'γ', latex: '\\gamma', group: 'greek' },
  { id: 'Delta', label: 'Delta', preview: 'Δ', latex: '\\Delta', group: 'greek' },
  { id: 'theta', label: 'Theta', preview: 'θ', latex: '\\theta', group: 'greek' },
  { id: 'lambda', label: 'Lambda', preview: 'λ', latex: '\\lambda', group: 'greek' },
  { id: 'mu', label: 'My', preview: 'μ', latex: '\\mu', group: 'greek' },
  { id: 'pi', label: 'Pi', preview: 'π', latex: '\\pi', group: 'greek' },
  { id: 'rho', label: 'Rho', preview: 'ρ', latex: '\\rho', group: 'greek' },
  { id: 'sigma', label: 'Sigma', preview: 'σ', latex: '\\sigma', group: 'greek' },
  { id: 'varphi', label: 'Phi', preview: 'φ', latex: '\\varphi', group: 'greek' },
  { id: 'omega', label: 'Omega', preview: 'ω', latex: '\\omega', group: 'greek' },
  { id: 'Omega', label: 'Großes Omega', preview: 'Ω', latex: '\\Omega', group: 'greek' },
]);

function isEscaped(text: string, index: number): boolean {
  let backslashes = 0;
  let pos = index - 1;
  while (pos >= 0 && text[pos] === '\\') {
    backslashes += 1;
    pos -= 1;
  }
  return backslashes % 2 === 1;
}

function appendText(segments: MathSegment[], content: string, raw: string): void {
  if (raw.length === 0) return;
  const last = segments[segments.length - 1];
  if (last && last.type === 'text') {
    last.content += content;
    last.raw += raw;
  } else {
    segments.push({ type: 'text', content, raw });
  }
}

/**
 * Splits a string into text, inline-math (`$...$`), and display-math (`$$...$$`) segments.
 *
 * Rules:
 * - `$$...$$` may span multiple lines and produces `display-math`.
 * - `$...$` is single-line, non-empty, and produces `inline-math`.
 * - `\$` outside math is treated as a literal `$` in text.
 * - Unterminated `$` or `$$` delimiters safely degrade to normal text.
 */
export function parseMathSegments(text: string): MathSegment[] {
  if (text.length === 0) {
    return [];
  }

  const segments: MathSegment[] = [];
  const len = text.length;
  let i = 0;

  while (i < len) {
    // Handle escaped dollar sign outside math: \$ -> literal $
    if (text[i] === '\\' && i + 1 < len && text[i + 1] === '$') {
      appendText(segments, '$', '\\$');
      i += 2;
      continue;
    }

    if (text[i] === '$') {
      // Display math: $$...$$
      if (i + 1 < len && text[i + 1] === '$') {
        let closeIdx = -1;
        for (let j = i + 2; j + 1 < len; j++) {
          if (text[j] === '$' && text[j + 1] === '$' && !isEscaped(text, j)) {
            closeIdx = j;
            break;
          }
        }

        if (closeIdx !== -1) {
          const inner = text.slice(i + 2, closeIdx);
          if (inner.trim().length > 0) {
            segments.push({
              type: 'display-math',
              content: inner.trim(),
              raw: text.slice(i, closeIdx + 2),
            });
            i = closeIdx + 2;
            continue;
          }
          // Empty $$$$ -> keep as literal text
          appendText(segments, '$$$$', '$$$$');
          i = closeIdx + 2;
          continue;
        }

        // Unterminated $$ -> treat as plain text
        appendText(segments, '$$', '$$');
        i += 2;
        continue;
      }

      // Inline math: $...$ (single-line, non-empty)
      let closeIdx = -1;
      for (let j = i + 1; j < len; j++) {
        if (text[j] === '\n' || text[j] === '\r') {
          break;
        }
        if (text[j] === '$' && !isEscaped(text, j)) {
          closeIdx = j;
          break;
        }
      }

      if (closeIdx !== -1) {
        const inner = text.slice(i + 1, closeIdx);
        if (inner.trim().length > 0) {
          segments.push({
            type: 'inline-math',
            content: inner,
            raw: text.slice(i, closeIdx + 1),
          });
          i = closeIdx + 1;
          continue;
        }
      }

      // Unterminated or empty $ -> literal text
      appendText(segments, '$', '$');
      i += 1;
      continue;
    }

    // Consume plain text until next $ or \
    const start = i;
    i += 1;
    while (i < len && text[i] !== '$' && text[i] !== '\\') {
      i += 1;
    }
    const chunk = text.slice(start, i);
    appendText(segments, chunk, chunk);
  }

  return segments;
}

export function hasMath(text: string): boolean {
  if (!text.includes('$')) {
    return false;
  }
  return parseMathSegments(text).some((segment) => segment.type !== 'text');
}
