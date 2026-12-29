import React, { useMemo, useRef, useState } from 'react';
import { extractNoteLinks } from '../utils/format';
import { hasUnescapedDollar } from '../utils/math';
import { IconExternalLink } from './Icons';
import { RichNodeText } from './RichNodeText';
import { Sheet } from './Sheet';

interface NoteSheetProps {
  nodeText: string;
  initialText: string;
  /** Every change; the note is saved when the sheet closes. */
  onDraftChange: (text: string) => void;
  onClose: () => void;
}

/** Reads and writes the note of a node on the iPhone, where there is no inspector. */
export function NoteSheet({
  nodeText,
  initialText,
  onDraftChange,
  onClose,
}: NoteSheetProps): React.ReactElement {
  const [text, setText] = useState(initialText);
  const fieldRef = useRef<HTMLTextAreaElement>(null);
  const noteLinks = useMemo(() => extractNoteLinks(text), [text]);

  return (
    <Sheet
      title="Notiz"
      label="Notiz"
      // A note is often opened only to be read, then the keyboard would cover it
      initialFocus={initialText.trim() ? undefined : fieldRef}
      onClose={onClose}
    >
      <div className="mm-note-node">
        <RichNodeText text={nodeText} placeholder="Neuer Knoten" />
      </div>
      <textarea
        ref={fieldRef}
        className="mm-input mm-note-field"
        rows={8}
        value={text}
        placeholder="Notiz zum Knoten…"
        aria-label="Notiz"
        onChange={(e) => {
          setText(e.target.value);
          onDraftChange(e.target.value);
        }}
      />
      {noteLinks.length > 0 && (
        <ul className="mm-inspector-note-links" aria-label="Links in der Notiz">
          {noteLinks.map((url) => (
            <li key={url}>
              <a
                href={url}
                target="_blank"
                rel="noopener noreferrer"
                className="mm-inspector-note-link"
              >
                <IconExternalLink size={13} />
                <span>{url}</span>
              </a>
            </li>
          ))}
        </ul>
      )}
      {hasUnescapedDollar(text) && (
        <div className="mm-note-preview">
          <RichNodeText text={text} />
        </div>
      )}
    </Sheet>
  );
}
