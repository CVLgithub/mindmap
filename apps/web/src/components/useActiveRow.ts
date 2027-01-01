import { useEffect, useRef, useState } from 'react';
import { isComposing } from '../utils/isComposing';

/** Arrow keys and Enter in a search field choose a row of the list below it; the focus stays in the field. */
export function useActiveRow(
  count: number,
  onPick: (index: number) => void,
  isDisabled: (index: number) => boolean = () => false,
  initialIndex = 0,
): {
  active: number;
  setActive: (index: number) => void;
  listRef: React.RefObject<HTMLDivElement>;
  onKeyDown: (e: React.KeyboardEvent) => void;
} {
  const [chosen, setActive] = useState(initialIndex);
  const listRef = useRef<HTMLDivElement>(null);

  /** The nearest usable row from `start` on, -1 if there is none. */
  const usable = (start: number, step: 1 | -1): number => {
    for (let i = 0; i < count; i++) {
      const index = (((start + i * step) % count) + count) % count;
      if (!isDisabled(index)) return index;
    }
    return -1;
  };
  const active = usable(chosen, 1);

  useEffect(() => {
    listRef.current?.querySelector('.is-active')?.scrollIntoView({ block: 'nearest' });
  }, [active]);

  const onKeyDown = (e: React.KeyboardEvent) => {
    if (isComposing(e) || active === -1 || !['ArrowDown', 'ArrowUp', 'Enter'].includes(e.key)) return;
    e.preventDefault();
    if (e.key === 'Enter') onPick(active);
    else setActive(e.key === 'ArrowDown' ? usable(active + 1, 1) : usable(active - 1, -1));
  };

  return { active, setActive, listRef, onKeyDown };
}
