export interface TextLine {
  text: string;
  /** 0 for lines without another one above them. */
  depth: number;
  task: { checked: boolean } | null;
}

/** Longer numbers are years and amounts that belong to the text. */
export const LIST_MARK = /^(?:[-*+•◦▪–]|\d{1,3}[.)])\s+/;
export const CHECKBOX = /^\[([ xX])\]\s+/;

export function measureIndent(space: string): number {
  let count = 0;
  for (const char of space) count += char === '\t' ? 4 - (count % 4) : 1;
  return count;
}

/**
 * Text without Markdown structure: one entry per line that has text, without its list mark. Deeper
 * indentation means one level more, however wide it is.
 */
export function parseTextLines(text: string): TextLine[] {
  const result: TextLine[] = [];
  const indents: number[] = [];
  for (const line of text.split(/\r\n|\r|\n/)) {
    const [, space = '', rest = ''] = /^(\s*)(.*)$/.exec(line) ?? [];
    let content = rest.replace(LIST_MARK, '').trim();
    const checkbox = CHECKBOX.exec(content);
    content = content.replace(CHECKBOX, '');
    if (!content || LIST_MARK.test(`${content} `)) continue;

    const indent = measureIndent(space);
    while (indents.length > 0 && indents[indents.length - 1]! >= indent) indents.pop();
    result.push({
      text: content,
      depth: indents.length,
      task: checkbox ? { checked: checkbox[1] !== ' ' } : null,
    });
    indents.push(indent);
  }
  return result;
}
