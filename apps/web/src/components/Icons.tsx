import React from 'react';

export interface IconProps {
  size?: number;
  className?: string;
}

const baseProps = (size: number, className?: string) => ({
  width: size,
  height: size,
  viewBox: '0 0 24 24',
  fill: 'none',
  stroke: 'currentColor',
  strokeWidth: 1.65,
  strokeLinecap: 'round' as const,
  strokeLinejoin: 'round' as const,
  className,
  'aria-hidden': true as const,
});

export function IconPlus({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M12 5v14M5 12h14" />
    </svg>
  );
}

export function IconMinus({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M5 12h14" />
    </svg>
  );
}

export function IconChevronLeft({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M15 6l-6 6 6 6" />
    </svg>
  );
}

export function IconChevronRight({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M9 6l6 6-6 6" />
    </svg>
  );
}

export function IconChevronDown({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M6 9l6 6 6-6" />
    </svg>
  );
}

export function IconMore({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <circle cx="5" cy="12" r="1.4" fill="currentColor" stroke="none" />
      <circle cx="12" cy="12" r="1.4" fill="currentColor" stroke="none" />
      <circle cx="19" cy="12" r="1.4" fill="currentColor" stroke="none" />
    </svg>
  );
}

export function IconUndo({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M9 7H4v5" />
      <path d="M4 12a8 8 0 1 1 2.3 5.7" />
    </svg>
  );
}

export function IconRedo({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M15 7h5v5" />
      <path d="M20 12a8 8 0 1 0-2.3 5.7" />
    </svg>
  );
}

export function IconAddChild({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="3" y="9" width="6" height="6" rx="1.8" />
      <path d="M9 12h4c1.5 0 2 0 3 0" />
      <path d="M18 9v6M15 12h6" />
    </svg>
  );
}

export function IconAddSibling({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="4" y="4" width="12" height="5.5" rx="1.8" />
      <rect x="4" y="14.5" width="12" height="5.5" rx="1.8" />
      <path d="M19.5 14v6M16.5 17h6" />
    </svg>
  );
}

export function IconEdit({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M15.8 4.2a2.1 2.1 0 0 1 3 3L8.5 17.5 4 19l1.5-4.5L15.8 4.2z" />
    </svg>
  );
}

export function IconCheckCircle({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <circle cx="12" cy="12" r="8.5" />
      <path d="M8.5 12.2l2.3 2.3 4.7-4.8" />
    </svg>
  );
}

export function IconCheckSquare({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="4" y="4" width="16" height="16" rx="4" />
      <path d="M8.5 12.2l2.3 2.3 4.7-4.8" />
    </svg>
  );
}

export function IconCheck({ size = 14, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)} strokeWidth={2.2}>
      <path d="M5 12.5l4.5 4.5L19 7.5" />
    </svg>
  );
}

export function IconTrash({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4.5 7h15" />
      <path d="M9.5 4h5" />
      <path d="M6.5 7l1 12a2 2 0 0 0 2 1.8h5a2 2 0 0 0 2-1.8l1-12" />
      <path d="M10 11v5M14 11v5" />
    </svg>
  );
}

export function IconRestore({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4 12a8 8 0 1 0 2.3-5.7L4 8.5" />
      <path d="M4 4v4.5h4.5" />
    </svg>
  );
}

export function IconSidebar({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="3.5" y="4.5" width="17" height="15" rx="2.5" />
      <path d="M9.5 4.5v15" />
    </svg>
  );
}

export function IconInspector({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="3.5" y="4.5" width="17" height="15" rx="2.5" />
      <path d="M14.5 4.5v15" />
    </svg>
  );
}

export function IconFit({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4 9V5.5A1.5 1.5 0 0 1 5.5 4H9" />
      <path d="M15 4h3.5A1.5 1.5 0 0 1 20 5.5V9" />
      <path d="M20 15v3.5a1.5 1.5 0 0 1-1.5 1.5H15" />
      <path d="M9 20H5.5A1.5 1.5 0 0 1 4 18.5V15" />
    </svg>
  );
}

export function IconSearch({ size = 18, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <circle cx="11" cy="11" r="6.5" />
      <path d="M16 16l4 4" />
    </svg>
  );
}

export function IconTheme({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <circle cx="12" cy="12" r="8" />
      <path d="M12 4a8 8 0 0 0 0 16V4z" fill="currentColor" stroke="none" />
    </svg>
  );
}

export function IconSun({ size = 18, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <circle cx="12" cy="12" r="4" />
      <path d="M12 3v2M12 19v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M3 12h2M19 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4" />
    </svg>
  );
}

export function IconMoon({ size = 18, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M19 14.5A7.5 7.5 0 0 1 9.5 5a7.5 7.5 0 1 0 9.5 9.5z" />
    </svg>
  );
}

export function IconHelp({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <circle cx="12" cy="12" r="8.5" />
      <path d="M9.5 9.5a2.5 2.5 0 0 1 4.8.8c0 1.6-2.3 2-2.3 3.4" />
      <circle cx="12" cy="17" r="0.8" fill="currentColor" stroke="none" />
    </svg>
  );
}

export function IconLink({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4.5 16.5C7 10 17 14 19.5 7.5" strokeDasharray="3 2.5" />
      <circle cx="4.5" cy="16.5" r="2" />
      <path d="M16.5 6.5l3 1-1 3" />
    </svg>
  );
}

export function IconCollapse({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M6 15l6-6 6 6" />
      <path d="M6 9h12" />
    </svg>
  );
}

export function IconExpand({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M6 9l6 6 6-6" />
      <path d="M6 15h12" />
    </svg>
  );
}

export function IconColor({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <circle cx="12" cy="12" r="7.5" />
      <circle cx="12" cy="12" r="3.5" fill="currentColor" stroke="none" />
    </svg>
  );
}

export function IconDuplicate({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="8.5" y="8.5" width="11" height="11" rx="2.2" />
      <path d="M15.5 8.5V6.7A2.2 2.2 0 0 0 13.3 4.5H6.7A2.2 2.2 0 0 0 4.5 6.7v6.6a2.2 2.2 0 0 0 2.2 2.2h1.8" />
    </svg>
  );
}

export function IconNote({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M6 4h9l4 4v12a1.5 1.5 0 0 1-1.5 1.5H6A1.5 1.5 0 0 1 4.5 20V5.5A1.5 1.5 0 0 1 6 4z" />
      <path d="M14.5 4v4.5H19" />
      <path d="M8.5 12h7M8.5 15.5h5" />
    </svg>
  );
}

export function IconClose({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M6 6l12 12M18 6L6 18" />
    </svg>
  );
}

export function IconQuickNote({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M13 3L5.5 13H12l-1 8 7.5-10H12l1-8z" />
    </svg>
  );
}

export function IconHome({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4 10.5L12 4l8 6.5" />
      <path d="M6.5 9.5V19a1 1 0 0 0 1 1h9a1 1 0 0 0 1-1V9.5" />
    </svg>
  );
}

export function IconImage({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="3.5" y="4.5" width="17" height="15" rx="2.5" />
      <circle cx="9" cy="9.5" r="1.5" />
      <path d="M20.5 15.5l-4.5-4.5-6 6" />
      <path d="M12.5 14.5l-2.5-2.5-5.5 5.5" />
    </svg>
  );
}

export function IconCamera({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4.5 8.5A2 2 0 0 1 6.5 6.5h2l1.2-2h4.6l1.2 2h2a2 2 0 0 1 2 2v8.5a2 2 0 0 1-2 2h-11a2 2 0 0 1-2-2V8.5z" />
      <circle cx="12" cy="12.8" r="3.2" />
    </svg>
  );
}

export function IconBrush({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M18.5 3.5a2.1 2.1 0 0 1 2 2.2c0 .6-.2 1.2-.7 1.6L11 16.2l-3.2-3.2L16.7 4.1a2.1 2.1 0 0 1 1.8-.6z" />
      <path d="M7.8 13C5.8 13.5 4.8 15 4.2 17.3c-.3 1.1-.8 2-1.7 2.4 2.2.8 5.2.6 6.8-1 1-1 1.4-2.1 1.7-2.5" />
    </svg>
  );
}

export function IconEraser({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M14.5 4.5l5 5-8.5 8.5H6.5l-2.5-2.5 10.5-11z" />
      <path d="M9.5 9.5l5 5" />
      <path d="M11 18h8.5" />
    </svg>
  );
}

export function IconDocument({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M6.5 3.5h7.5L18.5 8v12a1.5 1.5 0 0 1-1.5 1.5h-10.5A1.5 1.5 0 0 1 5 20V5a1.5 1.5 0 0 1 1.5-1.5z" />
      <path d="M14 3.5V8h4.5" />
      <path d="M8.5 12h7M8.5 15.5h5" />
    </svg>
  );
}

export function IconExternalLink({ size = 16, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M14 4.5h5.5V10" />
      <path d="M19.5 4.5L11 13" />
      <path d="M16.5 13.5v4.5a1.5 1.5 0 0 1-1.5 1.5H6A1.5 1.5 0 0 1 4.5 18V9A1.5 1.5 0 0 1 6 7.5h4.5" />
    </svg>
  );
}

export function IconHistory({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4.5 12a7.5 7.5 0 1 0 2.1-5.2L4.5 9" />
      <path d="M4.5 4.5V9H9" />
      <path d="M12 8.5v4l2.8 1.6" />
    </svg>
  );
}

export function IconDownload({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M12 4.5v10.5" />
      <path d="M7.5 11l4.5 4.5 4.5-4.5" />
      <path d="M5 19.5h14" />
    </svg>
  );
}

export function IconUpload({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M12 15V4.5" />
      <path d="M7.5 9L12 4.5 16.5 9" />
      <path d="M5 19.5h14" />
    </svg>
  );
}

export function IconOutline({ size = 18, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4.5 6.5h15" />
      <path d="M8.5 12h11" />
      <path d="M8.5 17.5h11" />
      <circle cx="5" cy="12" r="1" fill="currentColor" stroke="none" />
      <circle cx="5" cy="17.5" r="1" fill="currentColor" stroke="none" />
    </svg>
  );
}

export function IconMindmap({ size = 18, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="3.5" y="9.5" width="5.5" height="5" rx="1.5" />
      <rect x="14.5" y="4.5" width="6" height="4.5" rx="1.5" />
      <rect x="14.5" y="15" width="6" height="4.5" rx="1.5" />
      <path d="M9 12c2.5 0 2.5-5.2 5.5-5.2" />
      <path d="M9 12c2.5 0 2.5 5.2 5.5 5.2" />
    </svg>
  );
}

export function IconIndent({ size = 18, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4 6h16M10 12h10M10 18h10" />
      <path d="M4 10l3 2-3 2" />
    </svg>
  );
}

export function IconOutdent({ size = 18, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M4 6h16M10 12h10M10 18h10" />
      <path d="M7 10l-3 2 3 2" />
    </svg>
  );
}

export function IconPin({ size = 20, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M9 4h6l-1 6 3 3v2H7v-2l3-3-1-6zM12 15v5" />
    </svg>
  );
}

export function IconAutoLayout({ size = 18, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <rect x="3" y="9.5" width="5" height="5" rx="1.4" />
      <rect x="15" y="4" width="6" height="4" rx="1.3" />
      <rect x="15" y="10" width="6" height="4" rx="1.3" />
      <rect x="15" y="16" width="6" height="4" rx="1.3" />
      <path d="M8 12h3.5M11.5 6v12M11.5 6H15M11.5 12H15M11.5 18H15" />
    </svg>
  );
}

export function IconArrowUp({ size = 16, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M12 18V6M7 11l5-5 5 5" />
    </svg>
  );
}

export function IconArrowDown({ size = 16, className }: IconProps): React.ReactElement {
  return (
    <svg {...baseProps(size, className)}>
      <path d="M12 6v12M7 13l5 5 5-5" />
    </svg>
  );
}
