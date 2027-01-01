import { getHeapStatistics } from 'node:v8';

/** Smaller bodies go through without a look. Even many at the same time do not fill the heap. */
export const SMALL_BODY_BYTES = 256 * 1024;

/** The same for maps on the disk. */
const SMALL_FILE_BYTES = 1024 * 1024;
/** For reading and sending a map, in bytes per byte of its file. Measured like below, text beyond Latin-1. */
const HEAP_PER_FILE_BYTE = 4;

/** The rest is for the server itself, its search index and everything that happens at the same time. */
const SHARE_ALONE = 0.75;
/** Less, because then several estimates can be a little too low at the same time. */
const SHARE_TOGETHER = 0.6;

/** How often the whole text is in the heap at the same time, as request, map and file. */
const COPIES_OF_MAP = 5;
/** A sketch is only one long text and not compared with anything. */
export const COPIES_OF_SKETCH = 3;

/**
 * Estimate of the heap it takes to read this JSON and to save it as a map. Ten times the size is
 * normal for text beyond Latin-1, where every character takes two bytes, and `[{},{},…]` takes more.
 * The factors are measured with Node 22 (the smallest heap that survives) and rounded up.
 */
export function heapNeededFor(json: Buffer, copies = COPIES_OF_MAP): number {
  let characters = 0;
  let isWide = false;
  let containers = 0;
  let separators = 0;
  let keys = 0;
  let isText = false;
  for (let i = 0; i < json.length; i++) {
    const byte = json[i]!;
    // Files are indented, requests are not
    if (!isText && (byte === 0x20 || byte === 0x0a)) continue;
    if ((byte & 0xc0) !== 0x80) characters++;
    if (byte >= 0xc4) isWide = true;
    if (isText) {
      if (byte === 0x5c) {
        // An escaped character, `\u201e` as well
        i++;
        characters++;
        if (json[i] === 0x75) isWide = true;
      } else if (byte === 0x22) isText = false;
    } else if (byte === 0x22) isText = true;
    else if (byte === 0x7b || byte === 0x5b) containers++;
    else if (byte === 0x2c) separators++;
    else if (byte === 0x3a) keys++;
  }
  const text = characters * (isWide ? 2 : 1);
  const toRead = text + containers * 64 + separators * 8 + keys * 96;
  const toSave = text * copies + containers * 64 + separators * 16;
  return Math.max(toRead, toSave);
}

/** A line of Markdown or a node of Freeplane is short, but becomes a whole node with position and dates. */
const HEAP_PER_IMPORTED_NODE = 2500;

/** The same for a body with the text of a file to import. */
export function heapNeededForImport(json: Buffer): number {
  let nodes = 0;
  for (const mark of ['\\n', '<node']) {
    for (let at = json.indexOf(mark); at >= 0; at = json.indexOf(mark, at + mark.length)) nodes++;
  }
  return heapNeededFor(json) + nodes * HEAP_PER_IMPORTED_NODE;
}

/** The same for a map that is only on the disk. Nobody knows what is in it before reading. */
export const heapNeededForFile = (size: number): number => (size < SMALL_FILE_BYTES ? 0 : size * HEAP_PER_FILE_BYTE);

/** Lets in as many as fit next to each other, in the order they came. */
export class HeapRoom {
  private used = 0;
  private readonly waiting: Array<{ need: number; enter: () => void }> = [];

  /** The limit of the process grows with `--max-old-space-size`. */
  constructor(private readonly heapLimit: number = getHeapStatistics().heap_size_limit) {}

  /** Would it end the process, even alone? */
  isTooMuch(need: number): boolean {
    return need > this.heapLimit * SHARE_ALONE;
  }

  /** Resolves when there is room. Whoever got in has to call the answer once, when done. */
  async enter(need: number): Promise<() => void> {
    if (need === 0) return () => {};
    if (this.waiting.length > 0 || !this.fits(need)) {
      await new Promise<void>((enter) => this.waiting.push({ need, enter }));
    } else {
      this.used += need;
    }
    let isInside = true;
    return () => {
      if (!isInside) return;
      isInside = false;
      this.used -= need;
      this.letIn();
    };
  }

  private fits(need: number): boolean {
    return this.used === 0 || this.used + need <= this.heapLimit * SHARE_TOGETHER;
  }

  private letIn(): void {
    while (this.waiting.length > 0 && this.fits(this.waiting[0]!.need)) {
      const { need, enter } = this.waiting.shift()!;
      this.used += need;
      enter();
    }
  }
}
