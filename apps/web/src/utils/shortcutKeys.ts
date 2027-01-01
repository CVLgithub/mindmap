import { isMacPlatform } from './format';

type Keys = Pick<KeyboardEvent, 'key' | 'metaKey' | 'ctrlKey' | 'altKey' | 'shiftKey'>;

/** ⌘ on the Mac, where ⌃ belongs to the text fields (⌃K deletes to the end of the line) and the system. Else Ctrl. */
export const hasMod = (e: Pick<Keys, 'metaKey' | 'ctrlKey'>, isMac = isMacPlatform()): boolean =>
  isMac ? e.metaKey && !e.ctrlKey : e.ctrlKey || e.metaKey;

/**
 * ⌘F and ⌘K. They work while the text of a node is edited, too: there the text is marked at first, so the
 * words meant for the search would replace it.
 */
export const isSearchShortcut = (e: Keys, isMac = isMacPlatform()): boolean =>
  hasMod(e, isMac) && !(e.metaKey && e.ctrlKey) && !e.altKey && !e.shiftKey && ['f', 'k'].includes(e.key.toLowerCase());
