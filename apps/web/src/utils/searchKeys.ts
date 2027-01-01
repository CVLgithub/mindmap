/**
 * ⌘F and ⌘K. They work while the text of a node is edited, too: there the text is marked at first, so the
 * words meant for the search would replace it.
 */
export const isSearchShortcut = (e: {
  key: string;
  metaKey: boolean;
  ctrlKey: boolean;
  altKey: boolean;
  shiftKey: boolean;
}): boolean =>
  e.metaKey !== e.ctrlKey && !e.altKey && !e.shiftKey && ['f', 'k'].includes(e.key.toLowerCase());
