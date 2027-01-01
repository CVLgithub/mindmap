export interface Pasted {
  images: File[];
  /** Empty if the images are meant. */
  text: string;
}

const withoutExtension = (name: string): string => name.replace(/\.[^.]+$/, '');

/** File managers add the names of the copied files as text, some with their folder, some without the ending. */
function areNamesOf(text: string, files: File[]): boolean {
  const names = files.flatMap(({ name }) => [name, withoutExtension(name)]);
  return text
    .split('\n')
    .map((line) => line.trim().split(/[\\/]/).at(-1)!)
    .every((line) => !line || names.includes(line) || /^\S.*\.(png|jpe?g|gif|webp|svg|heic|heif|avif|tiff?|bmp)$/i.test(line));
}

/** Browsers copy an image as HTML with nothing but that image, together with its address as text. */
function isOnlyImage(html: string): boolean {
  const text = html
    .replace(/<!--[\s\S]*?-->/g, '')
    .replace(/<(style|script|title)\b[\s\S]*?<\/\1>/gi, '')
    .replace(/<[^>]*>|&nbsp;/g, '');
  return /<img\b/i.test(html) && !text.trim();
}

/** The same picture in several formats. Files have names of their own. */
const isOnePicture = (files: File[]): boolean =>
  files.every(({ name }) => /^image\.\w+$/i.test(name)) &&
  new Set(files.map(({ type }) => type)).size === files.length;

/**
 * What is meant when the clipboard has more than one kind of content. Spreadsheets and word processors add a
 * picture of the text, there the text counts.
 */
export function readPasted(data: Pick<DataTransfer, 'items' | 'getData'>): Pasted {
  const text = data.getData('text/plain');
  const files = [...data.items].flatMap((item) => {
    const file = item.type.startsWith('image/') ? item.getAsFile() : null;
    return file ? [file] : [];
  });
  const html = data.getData('text/html');
  // File managers copy no tables, so a name in there is the text of a cell
  const isText = text.trim() && !isOnlyImage(html) && (/<table\b/i.test(html) || !areNamesOf(text, files));
  if (files.length === 0 || isText) return { images: [], text };
  return { images: isOnePicture(files) ? files.slice(0, 1) : files, text: '' };
}
