/**
 * Closes an open menu on a click anywhere or on Escape. Escape then does nothing else, so the selected
 * node stays selected. Returns the cleanup for an effect.
 */
export function closeOnClickOrEscape(close: () => void): () => void {
  const onKeyDown = (e: KeyboardEvent) => {
    if (e.key !== 'Escape') return;
    e.preventDefault();
    e.stopPropagation();
    close();
  };
  window.addEventListener('keydown', onKeyDown, true);
  window.addEventListener('click', close);
  return () => {
    window.removeEventListener('keydown', onKeyDown, true);
    window.removeEventListener('click', close);
  };
}
