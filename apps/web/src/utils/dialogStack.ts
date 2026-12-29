/** Open dialogs, the topmost last. Shortcuts of the page do nothing while there is one. */
const openDialogs: symbol[] = [];

export function pushDialog(): { isTop: () => boolean; remove: () => void } {
  const id = Symbol('dialog');
  openDialogs.push(id);
  return {
    isTop: () => openDialogs[openDialogs.length - 1] === id,
    remove: () => {
      const index = openDialogs.indexOf(id);
      if (index !== -1) openDialogs.splice(index, 1);
    },
  };
}

export const isDialogOpen = (): boolean => openDialogs.length > 0;

/** Index of the element that Tab goes to, so that it circles. `current` is -1 if none has the focus. */
export function nextTabStop(count: number, current: number, backwards: boolean): number {
  if (count === 0) return -1;
  if (current === -1) return backwards ? count - 1 : 0;
  return (current + (backwards ? count - 1 : 1)) % count;
}
