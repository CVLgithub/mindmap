/**
 * For buttons that are greyed out while they cannot be used. Unlike `disabled` they keep the keyboard
 * focus, e.g. "undo" after the last step.
 */
export function softDisabled(
  disabled: boolean,
  onClick: (e: React.MouseEvent<HTMLButtonElement>) => void,
): { 'aria-disabled': boolean | undefined; onClick: (e: React.MouseEvent<HTMLButtonElement>) => void } {
  return {
    'aria-disabled': disabled || undefined,
    onClick: (e) => {
      if (!disabled) onClick(e);
    },
  };
}
