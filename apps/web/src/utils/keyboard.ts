/**
 * Holds the on-screen keyboard open until a node or a field takes over. iOS opens it only for a focus
 * inside the tap itself, so this has to run before anything is awaited. The field lies in the visible
 * area and has 16 px text, otherwise Safari would scroll or zoom.
 */
export function holdKeyboard(): { release: () => string } {
  const field = document.createElement('input');
  field.className = 'mm-keyboard-holder';
  field.setAttribute('aria-label', 'Text');
  field.setAttribute('autocomplete', 'off');
  document.body.append(field);
  field.focus({ preventScroll: true });
  return {
    /** Call it after the next field has the focus. Returns what was typed in the meantime. */
    release: () => {
      const typed = field.value;
      field.remove();
      return typed;
    },
  };
}
