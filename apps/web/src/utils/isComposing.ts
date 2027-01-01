/**
 * True while an input method, for example for Japanese, is still turning letters into a word. Enter and the
 * other keys belong to it then. Safari sends the Enter that ends it only afterwards, but with this key code.
 */
export const isComposing = (e: React.KeyboardEvent | KeyboardEvent): boolean => {
  const event = 'nativeEvent' in e ? e.nativeEvent : e;
  return event.isComposing || event.keyCode === 229;
};
