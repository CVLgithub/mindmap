import React from 'react';
import { usePaperlessUrl } from '../state/paperlessAddress';

interface PaperlessAnchorProps extends Omit<React.AnchorHTMLAttributes<HTMLAnchorElement>, 'href'> {
  documentId: number;
}

/** Opens a document in Paperless. Looks the same but does nothing until the server has said where that is. */
export function PaperlessAnchor({ documentId, ...rest }: PaperlessAnchorProps): React.ReactElement {
  const href = usePaperlessUrl(documentId);
  return <a {...rest} href={href} aria-disabled={href ? undefined : true} target="_blank" rel="noopener noreferrer" />;
}
