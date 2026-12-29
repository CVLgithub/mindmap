import katex from 'katex';

export interface MathSegment {
  type: 'text' | 'inline-math' | 'display-math';
  content: string;
  raw: string;
}

export interface RenderedMathResult {
  ok: boolean;
  html?: string;
  errorMessage?: string;
  raw: string;
}

export interface FormulaSnippet {
  id: string;
  label: string;
  title: string;
  latex: string;
  /** Cursor offset from the start of `latex` after insertion */
  cursorOffset: number;
  /** Optional prefix/suffix when wrapping selected text */
  wrapBefore?: string;
  wrapAfter?: string;
  /** If true, snippet itself already provides $ or $$ delimiters */
  isDelimiter?: boolean;
  group: 'structure' | 'calculus' | 'greek';
}

export const FORMULA_SNIPPETS: readonly FormulaSnippet[] = [
  {
    id: 'inline',
    label: '$x$',
    title: 'Inline-Formel ($…$)',
    latex: '$$',
    cursorOffset: 1,
    wrapBefore: '$',
    wrapAfter: '$',
    isDelimiter: true,
    group: 'structure',
  },
  {
    id: 'display',
    label: '$$',
    title: 'Abgesetzte Formel ($$…$$)',
    latex: '$$$$',
    cursorOffset: 2,
    wrapBefore: '$$',
    wrapAfter: '$$',
    isDelimiter: true,
    group: 'structure',
  },
  {
    id: 'frac',
    label: 'a/b',
    title: 'Bruch (\\frac{}{})',
    latex: '\\frac{}{}',
    cursorOffset: 6,
    wrapBefore: '\\frac{',
    wrapAfter: '}{}',
    group: 'structure',
  },
  {
    id: 'sqrt',
    label: '√x',
    title: 'Wurzel (\\sqrt{})',
    latex: '\\sqrt{}',
    cursorOffset: 6,
    wrapBefore: '\\sqrt{',
    wrapAfter: '}',
    group: 'structure',
  },
  {
    id: 'pow',
    label: 'xⁿ',
    title: 'Hochgestellt (^{})',
    latex: '^{}',
    cursorOffset: 2,
    wrapBefore: '^{',
    wrapAfter: '}',
    group: 'structure',
  },
  {
    id: 'sub',
    label: 'xᵢ',
    title: 'Tiefgestellt (_{})',
    latex: '_{}',
    cursorOffset: 2,
    wrapBefore: '_{',
    wrapAfter: '}',
    group: 'structure',
  },
  {
    id: 'int',
    label: '∫',
    title: 'Integral (\\int_{}^{})',
    latex: '\\int_{}^{} ',
    cursorOffset: 6,
    group: 'calculus',
  },
  {
    id: 'sum',
    label: '∑',
    title: 'Summe (\\sum_{}^{})',
    latex: '\\sum_{}^{} ',
    cursorOffset: 6,
    group: 'calculus',
  },
  {
    id: 'vec',
    label: 'v⃗',
    title: 'Vektorpfeil (\\vec{})',
    latex: '\\vec{}',
    cursorOffset: 5,
    wrapBefore: '\\vec{',
    wrapAfter: '}',
    group: 'calculus',
  },
  {
    id: 'partial',
    label: '∂/∂x',
    title: 'Partielle Ableitung (\\frac{\\partial}{\\partial })',
    latex: '\\frac{\\partial}{\\partial }',
    cursorOffset: 25,
    group: 'calculus',
  },
];

export const GREEK_SNIPPETS: readonly FormulaSnippet[] = [
  { id: 'alpha', label: 'α', title: 'Alpha (\\alpha)', latex: '\\alpha ', cursorOffset: 7, group: 'greek' },
  { id: 'beta', label: 'β', title: 'Beta (\\beta)', latex: '\\beta ', cursorOffset: 6, group: 'greek' },
  { id: 'gamma', label: 'γ', title: 'Gamma (\\gamma)', latex: '\\gamma ', cursorOffset: 7, group: 'greek' },
  { id: 'Delta', label: 'Δ', title: 'Delta (\\Delta)', latex: '\\Delta ', cursorOffset: 7, group: 'greek' },
  { id: 'theta', label: 'θ', title: 'Theta (\\theta)', latex: '\\theta ', cursorOffset: 7, group: 'greek' },
  { id: 'lambda', label: 'λ', title: 'Lambda (\\lambda)', latex: '\\lambda ', cursorOffset: 8, group: 'greek' },
  { id: 'mu', label: 'μ', title: 'My (\\mu)', latex: '\\mu ', cursorOffset: 4, group: 'greek' },
  { id: 'pi', label: 'π', title: 'Pi (\\pi)', latex: '\\pi ', cursorOffset: 4, group: 'greek' },
  { id: 'rho', label: 'ρ', title: 'Rho (\\rho)', latex: '\\rho ', cursorOffset: 5, group: 'greek' },
  { id: 'sigma', label: 'σ', title: 'Sigma (\\sigma)', latex: '\\sigma ', cursorOffset: 7, group: 'greek' },
  { id: 'varphi', label: 'φ', title: 'Phi (\\varphi)', latex: '\\varphi ', cursorOffset: 8, group: 'greek' },
  { id: 'omega', label: 'ω', title: 'Omega (\\omega)', latex: '\\omega ', cursorOffset: 7, group: 'greek' },
  { id: 'Omega', label: 'Ω', title: 'Großes Omega (\\Omega)', latex: '\\Omega ', cursorOffset: 7, group: 'greek' },
];

function isEscaped(text: string, index: number): boolean {
  let backslashes = 0;
  for (let i = index - 1; i >= 0 && text[i] === '\\'; i--) {
    backslashes += 1;
  }
  return backslashes % 2 === 1;
}

function unescapeDollar(text: string): string {
  return text.replace(/\\\$/g, '$');
}

/**
 * Splits node text into plain text, inline math ($...$), and display math ($$...$$).
 * Escaped `\$` remains a literal `$`. Unterminated delimiters remain safe plain text.
 */
export function parseMathSegments(text: string): MathSegment[] {
  if (!text || text.indexOf('$') === -1) {
    return text ? [{ type: 'text', content: unescapeDollar(text), raw: text }] : [];
  }

  const segments: MathSegment[] = [];
  let textStart = 0;
  let i = 0;
  const len = text.length;

  const pushText = (from: number, to: number) => {
    if (to <= from) return;
    const raw = text.slice(from, to);
    const content = unescapeDollar(raw);
    const prev = segments.length > 0 ? segments[segments.length - 1] : undefined;
    if (prev && prev.type === 'text') {
      prev.content += content;
      prev.raw += raw;
    } else {
      segments.push({ type: 'text', content, raw });
    }
  };

  while (i < len) {
    if (text[i] === '$' && !isEscaped(text, i)) {
      // Display math: $$...$$ (multiline allowed)
      if (i + 1 < len && text[i + 1] === '$') {
        let closeIdx = -1;
        let j = i + 2;
        while (j < len - 1) {
          if (text[j] === '$' && text[j + 1] === '$' && !isEscaped(text, j)) {
            closeIdx = j;
            break;
          }
          j += 1;
        }
        if (closeIdx !== -1) {
          const inner = text.slice(i + 2, closeIdx);
          if (inner.trim().length > 0) {
            pushText(textStart, i);
            segments.push({
              type: 'display-math',
              content: inner.trim(),
              raw: text.slice(i, closeIdx + 2),
            });
            i = closeIdx + 2;
            textStart = i;
            continue;
          }
        }
        // Unterminated or empty $$ -> keep as plain text
        i += 2;
        continue;
      }

      // Inline math: $...$ (single-line, non-empty)
      let closeIdx = -1;
      let j = i + 1;
      while (j < len) {
        if (text[j] === '\n') {
          break;
        }
        if (text[j] === '$' && !isEscaped(text, j)) {
          closeIdx = j;
          break;
        }
        j += 1;
      }

      if (closeIdx !== -1 && closeIdx > i + 1) {
        const inner = text.slice(i + 1, closeIdx);
        if (inner.trim().length > 0) {
          pushText(textStart, i);
          segments.push({
            type: 'inline-math',
            content: inner,
            raw: text.slice(i, closeIdx + 1),
          });
          i = closeIdx + 1;
          textStart = i;
          continue;
        }
      }
    }
    i += 1;
  }

  pushText(textStart, len);
  return segments;
}

export function hasMathSegments(text: string): boolean {
  if (!text || text.indexOf('$') === -1) return false;
  return parseMathSegments(text).some((s) => s.type !== 'text');
}

export function hasDisplayMath(text: string): boolean {
  if (!text || text.indexOf('$$') === -1) return false;
  return parseMathSegments(text).some((s) => s.type === 'display-math');
}

export function hasUnescapedDollar(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    if (text[i] === '$' && !isEscaped(text, i)) return true;
  }
  return false;
}

/* ================= KaTeX Rendering with Bounded Cache ================= */
const KATEX_CACHE_LIMIT = 500;
const katexCache = new Map<string, RenderedMathResult>();

function formatGermanKatexError(err: unknown): string {
  const raw = err instanceof Error ? err.message : String(err);
  const cleaned = raw.replace(/^KaTeX parse error:\s*/i, '').trim();
  const short = cleaned.length > 90 ? `${cleaned.slice(0, 87)}…` : cleaned;
  return short ? `Formelfehler: ${short}` : 'Formelfehler: ungültige LaTeX-Syntax';
}

export function renderLatexSafe(
  latex: string,
  displayMode: boolean,
  raw: string,
): RenderedMathResult {
  const cacheKey = `${displayMode ? 'D' : 'I'}:${latex}`;
  const cached = katexCache.get(cacheKey);
  if (cached) {
    return cached;
  }

  let result: RenderedMathResult;
  try {
    const html = katex.renderToString(latex, {
      displayMode,
      throwOnError: true,
      strict: 'ignore',
      trust: false,
    });
    result = { ok: true, html, raw };
  } catch (err) {
    result = {
      ok: false,
      errorMessage: formatGermanKatexError(err),
      raw,
    };
  }

  if (katexCache.size >= KATEX_CACHE_LIMIT) {
    const firstKey = katexCache.keys().next().value;
    if (firstKey !== undefined) {
      katexCache.delete(firstKey);
    }
  }
  katexCache.set(cacheKey, result);
  return result;
}

/* ================= Smart Formula Snippet Insertion ================= */

/**
 * Checks whether the caret at `pos` is currently inside an active `$...$` or `$$...$$` zone.
 */
export function isCursorInsideMath(text: string, pos: number): boolean {
  let mode: 'none' | 'inline' | 'display' = 'none';
  let i = 0;
  const limit = Math.min(pos, text.length);

  while (i < limit) {
    if (text[i] === '$' && !isEscaped(text, i)) {
      if (i + 1 < text.length && text[i + 1] === '$') {
        if (i + 1 >= limit) {
          // Caret is right between the two `$` of `$$`
          return mode !== 'none';
        }
        if (mode === 'display') {
          mode = 'none';
        } else if (mode === 'none') {
          mode = 'display';
        }
        i += 2;
        continue;
      } else {
        if (mode === 'inline') {
          mode = 'none';
        } else if (mode === 'none') {
          mode = 'inline';
        }
        i += 1;
        continue;
      }
    }
    if (mode === 'inline' && text[i] === '\n') {
      mode = 'none';
    }
    i += 1;
  }

  return mode !== 'none';
}

export function applyFormulaSnippet(
  text: string,
  selStart: number,
  selEnd: number,
  snippet: FormulaSnippet,
): { nextText: string; nextCursor: number } {
  const before = text.slice(0, selStart);
  const selected = text.slice(selStart, selEnd);
  const after = text.slice(selEnd);

  const insideMath = isCursorInsideMath(text, selStart);
  const needsDollarWrap = !snippet.isDelimiter && !insideMath;

  let inserted: string;
  let caretRelOffset: number;

  if (selected.length > 0 && snippet.wrapBefore !== undefined && snippet.wrapAfter !== undefined) {
    inserted = `${snippet.wrapBefore}${selected}${snippet.wrapAfter}`;
    if (snippet.id === 'frac') {
      // Place cursor inside denominator `{}` right after wrapping numerator
      caretRelOffset = snippet.wrapBefore.length + selected.length + 2;
    } else {
      caretRelOffset = inserted.length;
    }
  } else {
    inserted = snippet.latex;
    caretRelOffset = snippet.cursorOffset;
  }

  if (needsDollarWrap) {
    const wrapped = `$${inserted}$`;
    return {
      nextText: `${before}${wrapped}${after}`,
      nextCursor: before.length + 1 + caretRelOffset,
    };
  }

  return {
    nextText: `${before}${inserted}${after}`,
    nextCursor: before.length + caretRelOffset,
  };
}
