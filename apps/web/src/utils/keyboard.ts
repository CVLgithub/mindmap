export interface HeldKeyboard {
  /** Takes the focus back, e.g. after another tap. */
  hold: () => void;
  /** What was typed while the next field was not there yet. */
  typed: () => string;
  /** Call it once the next field has the focus. */
  release: () => void;
}

/**
 * Holds the on-screen keyboard open until a node or a field takes over. iOS opens it only for a focus
 * inside the tap itself, so this has to run before anything is awaited. The field lies in the visible
 * area and has 16 px text, otherwise Safari would scroll or zoom.
 */
export function holdKeyboard(): HeldKeyboard {
  const field = document.createElement('input');
  field.className = 'mm-keyboard-holder';
  field.setAttribute('aria-label', 'Text');
  field.setAttribute('autocomplete', 'off');
  document.body.append(field);
  const hold = () => field.focus({ preventScroll: true });
  hold();
  return {
    hold,
    typed: () => field.value,
    release: () => field.remove(),
  };
}
