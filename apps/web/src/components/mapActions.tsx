import type { MapSummary } from '../api/client';
import { isQuickNotesMap } from '../state/mapList';
import { IconDuplicate, IconEdit, IconPin, IconTrash, type IconProps } from './Icons';

/** What the lists of maps offer for each row. */
export interface MapActionHandlers {
  onTogglePin: (map: MapSummary) => void;
  onRename: (map: MapSummary) => void;
  onDuplicate: (map: MapSummary) => void;
  onDelete: (map: MapSummary) => void;
}

export interface MapAction {
  label: string;
  Icon: (props: IconProps) => React.ReactElement;
  run: () => void;
  danger?: boolean;
}

/** `togglePin` is a hook for the list to keep its place while the sections change. */
export function mapActions(
  map: MapSummary,
  handlers: MapActionHandlers,
  togglePin: () => void,
): MapAction[] {
  const pin = {
    label: map.pinned ? 'Nicht mehr anpinnen' : 'Anpinnen',
    Icon: IconPin,
    run: togglePin,
  };
  return [
    // „Schnellnotizen“ always stays at the top
    ...(isQuickNotesMap(map) ? [] : [pin]),
    { label: 'Umbenennen', Icon: IconEdit, run: () => handlers.onRename(map) },
    { label: 'Duplizieren', Icon: IconDuplicate, run: () => handlers.onDuplicate(map) },
    { label: 'In den Papierkorb', Icon: IconTrash, run: () => handlers.onDelete(map), danger: true },
  ];
}
