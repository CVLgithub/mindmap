import fs from 'node:fs';
import { expect, it } from 'vitest';
import { decodeText } from '../decodeText';

// The Mac app runs the same cases
const cases = JSON.parse(
  fs.readFileSync(new URL('../../../../../packages/core/test-fixtures/text-decoding-cases.json', import.meta.url), 'utf8'),
) as Array<{ name: string; hex: string; text: string | null }>;

it.each(cases)('reads the text of a file: $name', ({ hex, text }) => {
  expect(decodeText(Uint8Array.from(Buffer.from(hex, 'hex')))).toBe(text);
});
