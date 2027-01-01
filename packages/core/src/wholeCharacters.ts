const HALF = /\p{Surrogate}/u;
const HALVES = /\p{Surrogate}/gu;

/**
 * An emoji takes up two places in a string, and cutting between them leaves half of a character. Nothing can
 * show that, and Swift refuses to read any JSON with it, so the whole map would be lost to the Mac app.
 */
export function withWholeCharacters(text: string): string {
  return text.replace(HALVES, '\ufffd');
}

/** Built in since Node 20 and Safari 16.4, and several times faster. */
const isWhole = (text: string & { isWellFormed?: () => boolean }): boolean =>
  text.isWellFormed ? text.isWellFormed() : !HALF.test(text);

/** Looks at every text of a map whenever it is saved, and nearly always in vain. So it must not copy anything. */
function hasHalfCharacter(value: unknown): boolean {
  if (typeof value === 'string') return !isWhole(value);
  if (typeof value !== 'object' || value === null) return false;
  if (Array.isArray(value)) return value.some(hasHalfCharacter);
  for (const key in value) {
    if (!isWhole(key) || hasHalfCharacter((value as Record<string, unknown>)[key])) return true;
  }
  return false;
}

/** The same value, also in objects and arrays. Whatever needs no change is not copied. */
export function withWholeCharactersInside<T>(value: T): T {
  if (!hasHalfCharacter(value)) return value;
  if (typeof value === 'string') return withWholeCharacters(value) as T;
  if (Array.isArray(value)) return value.map(withWholeCharactersInside) as T;
  const entries = Object.entries(value as Record<string, unknown>);
  return Object.fromEntries(entries.map(([key, item]) => [withWholeCharacters(key), withWholeCharactersInside(item)])) as T;
}

const graphemes =
  typeof Intl !== 'undefined' && 'Segmenter' in Intl ? new Intl.Segmenter(undefined, { granularity: 'grapheme' }) : null;

/** What somebody sees as characters. An emoji can be made of several that stand for one each on their own. */
export function visibleCharacters(text: string): string[] {
  // Firefox only has this since 2024
  return graphemes ? Array.from(graphemes.segment(text), ({ segment }) => segment) : Array.from(text);
}
