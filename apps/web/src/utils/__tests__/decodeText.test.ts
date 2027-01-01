import { describe, expect, it } from 'vitest';
import { decodeText } from '../decodeText';

const utf8 = (text: string) => new TextEncoder().encode(text);

describe('decodeText', () => {
  it('reads UTF-8, with and without a mark at the start', () => {
    expect(decodeText(utf8('# Größe 中文 😀'))).toBe('# Größe 中文 😀');
    expect(decodeText(new Uint8Array([0xef, 0xbb, 0xbf, ...utf8('Größe')]))).toBe('Größe');
  });

  it('reads Windows-1252 if it is no UTF-8', () => {
    expect(decodeText(new Uint8Array([0x47, 0x72, 0xf6, 0xdf, 0x65, 0x0d, 0x0a, 0x80]))).toBe('Größe\r\n€');
  });

  it('reads UTF-16 with a mark', () => {
    expect(decodeText(new Uint8Array([0xff, 0xfe, 0xf6, 0x00]))).toBe('ö');
    expect(decodeText(new Uint8Array([0xfe, 0xff, 0x00, 0xf6]))).toBe('ö');
  });

  it('rejects what is no text', () => {
    expect(decodeText(new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13]))).toBeNull();
    expect(decodeText(new Uint8Array([0xff, 0xd8, 0xff, 0xe1, 0x10, 0x45]))).toBeNull();
  });
});
