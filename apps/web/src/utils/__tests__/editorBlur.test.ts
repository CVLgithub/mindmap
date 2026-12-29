import { describe, expect, it } from 'vitest';
import { isWindowBlur } from '../editorBlur';

const field = (active: 'field' | 'body') => {
  const el = { ownerDocument: { activeElement: null as unknown } };
  el.ownerDocument.activeElement = active === 'field' ? el : {};
  return el as unknown as Element;
};

describe('isWindowBlur', () => {
  it('recognises a window switch: the field stays the active element', () => {
    expect(isWindowBlur(field('field'))).toBe(true);
  });

  it('treats a click elsewhere or a closed keyboard as leaving the field', () => {
    expect(isWindowBlur(field('body'))).toBe(false);
  });
});
