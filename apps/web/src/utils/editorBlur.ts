/**
 * True if a field lost focus only because the whole window did: it then stays the active element and
 * gets the focus back later. Closing the iPhone keyboard or clicking elsewhere really leaves the field.
 */
export function isWindowBlur(field: Element): boolean {
  return field.ownerDocument.activeElement === field;
}
