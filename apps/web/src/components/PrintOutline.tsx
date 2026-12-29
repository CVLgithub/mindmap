import React, { useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { getHiddenDescendantCount, getVisibleNodeIds, type MindmapDocument } from '@mindmap/core';
import { assetUrl } from '../api/client';
import { EXPORT_BRANCH_COLORS } from '../utils/exportVisual';
import { computeEffectiveColors, computeNodeDepths } from '../utils/format';
import { RichNodeText } from './RichNodeText';

const LOAD_TIMEOUT_MS = 15_000;
const MAX_INDENT = 8;

interface PrintOutlineProps {
  doc: MindmapDocument;
  skipCollapsed: boolean;
  /** After the print dialog has been opened. */
  onPrinted: () => void;
}

const loaded = (image: HTMLImageElement): Promise<unknown> =>
  image.complete
    ? Promise.resolve()
    : new Promise((resolve) => {
        image.addEventListener('load', resolve, { once: true });
        image.addEventListener('error', resolve, { once: true });
      });

/**
 * The map as a list on paper: real text, formulas, notes and images. It opens the print dialog by itself.
 * Keep it mounted until the user goes on: on the iPhone `print` returns before the pages are made.
 */
export function PrintOutline({
  doc,
  skipCollapsed,
  onPrinted,
}: PrintOutlineProps): React.ReactElement {
  const frameRef = useRef<HTMLDivElement>(null);
  const onPrintedRef = useRef(onPrinted);
  onPrintedRef.current = onPrinted;

  useEffect(() => {
    let isActive = true;
    const appTitle = document.title;
    document.documentElement.classList.add('mm-printing');
    const print = async () => {
      const images = [...frameRef.current!.querySelectorAll('img')].map(loaded);
      await Promise.race([
        Promise.all([...images, document.fonts?.ready]),
        new Promise((resolve) => window.setTimeout(resolve, LOAD_TIMEOUT_MS)),
      ]);
      // One more frame for the frames of missing images
      await new Promise((resolve) => window.setTimeout(resolve, 50));
      if (!isActive) return;
      document.title = doc.title; // the name of the file when saved as PDF
      window.print();
      onPrintedRef.current();
    };
    void print();
    return () => {
      isActive = false;
      document.title = appTitle;
      document.documentElement.classList.remove('mm-printing');
    };
  }, [doc]);

  const rows = useMemo(() => {
    const shown = skipCollapsed
      ? doc
      : {
          ...doc,
          nodes: Object.fromEntries(
            Object.values(doc.nodes).map((node) => [node.id, { ...node, collapsed: false }]),
          ),
        };
    const depths = computeNodeDepths(doc);
    const colors = computeEffectiveColors(doc);
    return getVisibleNodeIds(shown).map((id) => ({
      node: doc.nodes[id]!,
      depth: depths.get(id) ?? 0,
      color: EXPORT_BRANCH_COLORS[colors.get(id) ?? 'slate'].text,
      hidden: getHiddenDescendantCount(shown, id),
    }));
  }, [doc, skipCollapsed]);
  const shownIds = new Set(rows.map(({ node }) => node.id));
  const links = doc.crossLinks.filter((l) => shownIds.has(l.fromId) && shownIds.has(l.toId));

  return createPortal(
    <div ref={frameRef} className="mm-print" aria-hidden="true">
      {rows.map(({ node, depth, color, hidden }) => (
        <div
          key={node.id}
          className={`mm-print-row is-level-${Math.min(depth, 2)}${node.task?.checked ? ' is-done' : ''}`}
          style={{
            marginLeft: `${Math.max(0, Math.min(depth, MAX_INDENT) - 1) * 6}mm`,
            ...(depth === 1 && !node.task?.checked && { color }),
          }}
        >
          {node.task ? (
            <span className="mm-print-mark">{node.task.checked ? '☑' : '☐'}</span>
          ) : (
            depth > 1 && <span className="mm-print-mark">•</span>
          )}
          <div className="mm-print-content">
            <RichNodeText text={node.text} placeholder="Leerer Knoten" />
            {hidden > 0 && <div className="mm-print-extra">{hidden} Knoten eingeklappt</div>}
            {node.note?.trim() && (
              <div className="mm-print-note">
                <RichNodeText text={node.note.trim()} />
              </div>
            )}
            {node.attachments.length > 0 && (
              <div className="mm-print-images">
                {node.attachments.map((attachment) => (
                  <PrintImage
                    key={attachment.id}
                    src={assetUrl(doc.id, attachment.filename, attachment.createdAt)}
                  />
                ))}
              </div>
            )}
            {node.paperlessLinks.map((link) => (
              <div key={link.documentId} className="mm-print-extra">
                Dokument: {link.title}
              </div>
            ))}
          </div>
        </div>
      ))}
      {links.length > 0 && (
        <div className="mm-print-links">
          <div className="mm-print-row is-level-1">
            <div className="mm-print-content">
              <div className="mm-node-text">Querverbindungen</div>
            </div>
          </div>
          {links.map((link) => (
            <div key={link.id} className="mm-print-row is-level-2">
              <span className="mm-print-mark">•</span>
              <div className="mm-print-content">
                <RichNodeText
                  text={`${doc.nodes[link.fromId]!.text} → ${doc.nodes[link.toId]!.text}${link.label ? ` (${link.label})` : ''}`}
                />
              </div>
            </div>
          ))}
        </div>
      )}
    </div>,
    document.body,
  );
}

function PrintImage({ src }: { src: string }): React.ReactElement {
  const [failed, setFailed] = useState(false);
  if (failed) return <span className="mm-print-missing">Bild fehlt</span>;
  return <img src={src} alt="" onError={() => setFailed(true)} />;
}
