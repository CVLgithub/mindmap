export interface TextLine {
  text: string;
  /** 0 for lines without another one above them. */
  depth: number;
  task: { checked: boolean } | null;
}

/** Longer numbers are years and amounts that belong to the text. */
export const LIST_MARK = /^(?:[-*+•◦▪–]|\d{1,3}[.)])\s+/;
export const CHECKBOX = /^\[([ xX])\]\s+/;
/** Word processors, web pages and notes also have others than the usual ones. */
const LINE_BREAK = /\r\n|[\n\r\v\f\u0085\u2028\u2029]/;
const INDENT = /^[\s\u200b\u2060]*/;
const WITHOUT_WIDTH = /[\u200b\u2060\ufeff]/;

export function measureIndent(space: string): number {
  let count = 0;
  for (const char of space) {
    if (!WITHOUT_WIDTH.test(char)) count += char === '\t' ? 4 - (count % 4) : 1;
  }
  return count;
}

/**
 * Which lines are items of a numbered list: another one right above or below, with the same indentation and
 * perhaps deeper lines between, has the number before or after. Alone, „3. Oktober“ is a date.
 */
export function countingLines(lines: string[]): Set<number> {
  const counting = new Set<number>();
  const open: Array<{ indent: number; number: number; index: number }> = [];
  lines.forEach((line, index) => {
    const space = INDENT.exec(line)![0];
    const rest = line.slice(space.length);
    if (!rest) return;
    const indent = measureIndent(space);
    while (open.length > 0 && open[open.length - 1]!.indent > indent) open.pop();
    const before = open[open.length - 1]?.indent === indent ? open.pop() : undefined;
    const number = /^(\d{1,3})[.)](?:\s|$)/.exec(rest)?.[1];
    if (number === undefined) return;
    if (before?.number === Number(number) - 1) counting.add(before.index).add(index);
    open.push({ indent, number: Number(number), index });
  });
  return counting;
}

/** The mark of a list item at the start of `rest`, with the space behind it. Numbers only if they count something. */
export function listMarkOf(rest: string, isCounting: boolean): string {
  const mark = LIST_MARK.exec(rest)?.[0] ?? '';
  return !/^\d/.test(mark) || isCounting || CHECKBOX.test(`${rest.slice(mark.length)} `) ? mark : '';
}

/**
 * Text without Markdown structure: one entry per line that has text, without its list mark. Deeper
 * indentation means one level more, however wide it is.
 */
export function parseTextLines(text: string): TextLine[] {
  const result: TextLine[] = [];
  const indents: number[] = [];
  const lines = text.split(LINE_BREAK);
  const counting = countingLines(lines);
  lines.forEach((line, index) => {
    const space = INDENT.exec(line)![0];
    const rest = `${line.slice(space.length).trim()} `;
    const marked = rest.slice(listMarkOf(rest, counting.has(index)).length);
    const checkbox = CHECKBOX.exec(marked);
    const content = marked.slice(checkbox?.[0].length ?? 0).trim();
    if (!content) return;

    const indent = measureIndent(space);
    while (indents.length > 0 && indents[indents.length - 1]! >= indent) indents.pop();
    result.push({
      text: content,
      depth: indents.length,
      task: checkbox ? { checked: checkbox[1] !== ' ' } : null,
    });
    indents.push(indent);
  });
  return result;
}
