/**
 * The text of a file. Older programs write Windows-1252, which is no valid UTF-8 as soon as there is an umlaut.
 * Returns null if it is no text at all.
 */
export function decodeText(bytes: Uint8Array): string | null {
  const [first, second] = bytes;
  if (first === 0xff && second === 0xfe) return new TextDecoder('utf-16le').decode(bytes);
  if (first === 0xfe && second === 0xff) return new TextDecoder('utf-16be').decode(bytes);
  if (bytes.includes(0)) return null;
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    // Text has tabs, line breaks and page breaks below the space, and nothing else
    const isBinary = bytes.some((byte) => byte < 0x09 || (byte > 0x0d && byte < 0x20));
    return isBinary ? null : new TextDecoder('windows-1252').decode(bytes);
  }
}
