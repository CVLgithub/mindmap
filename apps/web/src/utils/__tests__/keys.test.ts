import { expect, it } from 'vitest';
import { isComposing } from '../isComposing';
import { isSearchShortcut } from '../searchKeys';

const key = (event: Partial<KeyboardEvent>) =>
  ({ key: '', keyCode: 0, isComposing: false, metaKey: false, ctrlKey: false, altKey: false, shiftKey: false, ...event }) as KeyboardEvent;

it('knows the keys that belong to an input method', () => {
  expect(isComposing(key({ key: 'Enter', keyCode: 13 }))).toBe(false);
  expect(isComposing(key({ key: 'Enter', keyCode: 13, isComposing: true }))).toBe(true);
  // Safari: the Enter that ends it comes after the end
  expect(isComposing(key({ key: 'Enter', keyCode: 229 }))).toBe(true);
  expect(isComposing({ nativeEvent: key({ keyCode: 229 }) } as unknown as React.KeyboardEvent)).toBe(true);
});

it('knows the shortcuts of both searches', () => {
  expect(isSearchShortcut(key({ key: 'f', ctrlKey: true }))).toBe(true);
  expect(isSearchShortcut(key({ key: 'K', metaKey: true }))).toBe(true);
  expect(isSearchShortcut(key({ key: 'f' }))).toBe(false);
  expect(isSearchShortcut(key({ key: 'b', ctrlKey: true }))).toBe(false);
  // Full screen on the Mac
  expect(isSearchShortcut(key({ key: 'f', metaKey: true, ctrlKey: true }))).toBe(false);
  expect(isSearchShortcut(key({ key: 'f', metaKey: true, shiftKey: true }))).toBe(false);
});
