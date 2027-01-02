import React, { useLayoutEffect, useMemo, useRef } from 'react';
import {
  MAX_CROSS_LINK_LABEL,
  crossLinkLabelAfterEdit,
  type CrossLink,
  type MindmapDocument,
  type MindmapNode,
  type NodeAttachment,
  type NodeColorId,
} from '@mindmap/core';
import { assetUrl } from '../api/client';
import { BRANCH_COLORS, extractNoteLinks, formatDateTime, isTouchDevice } from '../utils/format';
import { hasUnescapedDollar } from '../utils/math';
import { softDisabled } from '../utils/softDisabled';
import { RichNodeText } from './RichNodeText';
import { PaperlessAnchor } from './PaperlessAnchor';
import {
  IconBrush,
  IconCamera,
  IconClose,
  IconCollapse,
  IconDocument,
  IconEdit,
  IconExpand,
  IconExternalLink,
  IconImage,
  IconLink,
  IconTrash,
} from './Icons';

interface InspectorPanelProps {
  open: boolean;
  doc: MindmapDocument;
  node: MindmapNode | null;
  selectedLink?: CrossLink | null;
  onClose: () => void;
  onSetColor: (nodeId: string, color: NodeColorId | null) => void;
  onToggleTask: (nodeId: string) => void;
  onToggleChecked: (nodeId: string) => void;
  onToggleCollapse: (nodeId: string) => void;
  /** Called with every letter. */
  onSetNote: (nodeId: string, note: string) => void;
  onLeaveNote: () => void;
  onStartConnect: (nodeId: string) => void;
  onJumpToNode: (nodeId: string) => void;
  onEditCrossLink: (link: CrossLink) => void;
  onUpdateCrossLinkLabel?: (linkId: string, label: string) => void;
  onDeleteCrossLink: (linkId: string) => void;
  onPickImage: (nodeId: string) => void;
  onPickCamera: (nodeId: string) => void;
  onNewSketch: (nodeId: string) => void;
  onOpenAttachment: (nodeId: string, attachment: NodeAttachment) => void;
  onEditSketch: (nodeId: string, attachment: NodeAttachment) => void;
  onDeleteAttachment: (nodeId: string, attachment: NodeAttachment) => void;
  onOpenPaperless: (nodeId: string) => void;
  onRemovePaperlessLink: (nodeId: string, documentId: number) => void;
}

export function InspectorPanel({
  open,
  doc,
  node,
  selectedLink = null,
  onClose,
  onSetColor,
  onToggleTask,
  onToggleChecked,
  onToggleCollapse,
  onSetNote,
  onLeaveNote,
  onStartConnect,
  onJumpToNode,
  onEditCrossLink,
  onUpdateCrossLinkLabel,
  onDeleteCrossLink,
  onPickImage,
  onPickCamera,
  onNewSketch,
  onOpenAttachment,
  onEditSketch,
  onDeleteAttachment,
  onOpenPaperless,
  onRemovePaperlessLink,
}: InspectorPanelProps): React.ReactElement {
  const asideRef = useRef<HTMLElement | null>(null);
  const noteRef = useRef<HTMLTextAreaElement | null>(null);
  const relatedLinks = node
    ? doc.crossLinks.filter((l) => l.fromId === node.id || l.toId === node.id)
    : [];
  const noteLinks = useMemo(() => extractNoteLinks(node?.note), [node?.note]);
  const canToggleCollapse = Boolean(node && (node.childIds.length > 0 || node.collapsed));

  useLayoutEffect(() => {
    const ta = noteRef.current;
    if (!ta) return;
    const panelH = asideRef.current?.clientHeight || window.innerHeight * 0.85;
    const maxH = Math.max(120, Math.floor(panelH * 0.48));
    ta.style.height = 'auto';
    const nextH = Math.max(118, Math.min(ta.scrollHeight + 2, maxH));
    ta.style.height = `${nextH}px`;
  }, [open, node?.id, node?.note]);

  return (
    <aside
      ref={asideRef}
      className={`mm-inspector mm-glass--panel${open ? ' is-open' : ''}`}
      aria-label="Knoten-Details"
      aria-hidden={!open}
    >
      <div className="mm-inspector-head">
        <span className="mm-inspector-title">Details</span>
        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onClick={onClose}
          aria-label="Details schließen"
        >
          <IconClose size={16} />
        </button>
      </div>

      {!node && selectedLink ? (
        <div className="mm-inspector-body">
          <section className="mm-inspector-section">
            <div className="mm-inspector-label">Querverbindung</div>
            <div className="mm-inspector-links">
              <button
                type="button"
                className="mm-inspector-link-main"
                onClick={() => onJumpToNode(selectedLink.fromId)}
              >
                <span className="mm-inspector-link-target">
                  Von: {doc.nodes[selectedLink.fromId]?.text || 'Knoten'}
                </span>
              </button>
              <button
                type="button"
                className="mm-inspector-link-main"
                onClick={() => onJumpToNode(selectedLink.toId)}
              >
                <span className="mm-inspector-link-target">
                  Zu: {doc.nodes[selectedLink.toId]?.text || 'Knoten'}
                </span>
              </button>
            </div>
          </section>

          <section className="mm-inspector-section">
            <label htmlFor="mm-inspector-link-label" className="mm-inspector-label">
              Beschriftung
            </label>
            <input
              id="mm-inspector-link-label"
              key={selectedLink.id}
              type="text"
              className="mm-input"
              maxLength={Math.max(MAX_CROSS_LINK_LABEL, selectedLink.label.length)}
              defaultValue={selectedLink.label}
              placeholder="z. B. hängt ab von"
              onBlur={(e) => {
                const next = crossLinkLabelAfterEdit(e.currentTarget.value, selectedLink.label);
                if (next !== selectedLink.label) {
                  onUpdateCrossLinkLabel?.(selectedLink.id, next);
                }
              }}
              onKeyDown={(e) => {
                if (e.key === 'Enter' || e.key === 'Escape') {
                  e.preventDefault();
                  e.currentTarget.blur();
                }
              }}
            />
          </section>

          <section className="mm-inspector-section">
            <button
              type="button"
              className="mm-btn mm-btn--danger"
              onClick={() => onDeleteCrossLink(selectedLink.id)}
            >
              <IconTrash size={15} />
              <span>Löschen</span>
            </button>
          </section>
        </div>
      ) : !node ? (
        <div className="mm-inspector-empty">
          Wähle einen Knoten aus, um Farbe, Aufgabe, Notiz und Verbindungen zu bearbeiten.
        </div>
      ) : (
        <div className="mm-inspector-body">
          <div className="mm-inspector-node-name" title={node.text || 'Leerer Knoten'}>
            <RichNodeText text={node.text} placeholder="Leerer Knoten" />
          </div>

          <section className="mm-inspector-section">
            <label htmlFor="mm-inspector-note" className="mm-inspector-label">
              Notiz
            </label>
            <textarea
              ref={noteRef}
              id="mm-inspector-note"
              className="mm-inspector-textarea"
              rows={5}
              value={node.note ?? ''}
              onChange={(e) => onSetNote(node.id, e.target.value)}
              onBlur={onLeaveNote}
              placeholder="Notiz zum Knoten…"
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
                      title={url}
                    >
                      <IconExternalLink size={13} />
                      <span>{url}</span>
                    </a>
                  </li>
                ))}
              </ul>
            )}
            {node.note && hasUnescapedDollar(node.note) && (
              <div className="mm-inspector-math-preview" aria-live="polite">
                <div className="mm-inspector-label">Formelvorschau</div>
                <RichNodeText text={node.note} />
              </div>
            )}
          </section>

          <section className="mm-inspector-section">
            <div className="mm-inspector-label">Astfarbe</div>
            <div className="mm-inspector-colors" role="radiogroup" aria-label="Astfarbe">
              {BRANCH_COLORS.map((c) => (
                <button
                  key={c.id}
                  type="button"
                  role="radio"
                  aria-checked={node.color === c.id}
                  aria-label={c.label}
                  title={c.label}
                  className={`mm-color-dot-btn${node.color === c.id ? ' is-selected' : ''}`}
                  onClick={() => onSetColor(node.id, c.id)}
                >
                  <span
                    className="mm-color-dot-inner"
                    style={{ backgroundColor: c.dotVar }}
                  />
                </button>
              ))}
              <button
                type="button"
                role="radio"
                aria-checked={node.color === null}
                aria-label="Keine Farbe"
                title="Keine"
                className={`mm-color-dot-btn${node.color === null ? ' is-selected' : ''}`}
                onClick={() => onSetColor(node.id, null)}
              >
                <span className="mm-color-dot-inner mm-color-dot-inner--none" />
              </button>
            </div>
          </section>

          <section className="mm-inspector-section">
            <div className="mm-inspector-label">Aufgabe & Teilbaum</div>
            <div className="mm-inspector-row">
              <button
                type="button"
                className={`mm-btn mm-btn--sm ${node.task ? 'mm-btn--primary' : 'mm-btn--tonal'}`}
                onClick={() => onToggleTask(node.id)}
              >
                {node.task ? 'Checkbox entfernen' : 'Checkbox hinzufügen'}
              </button>
              {node.task && (
                <button
                  type="button"
                  className="mm-btn mm-btn--sm mm-btn--tonal"
                  onClick={() => onToggleChecked(node.id)}
                >
                  {node.task.checked ? 'Als offen markieren' : 'Als erledigt markieren'}
                </button>
              )}
              <button
                type="button"
                className="mm-btn mm-btn--sm mm-btn--tonal"
                {...softDisabled(!canToggleCollapse, () => onToggleCollapse(node.id))}
              >
                {node.collapsed ? <IconExpand size={15} /> : <IconCollapse size={15} />}
                <span>{node.collapsed ? 'Ausklappen' : 'Einklappen'}</span>
              </button>
            </div>
          </section>

          {/* Etappe 3: Bilder & SVG-Skizzen */}
          <section className="mm-inspector-section">
            <div className="mm-inspector-label">Bilder & Skizzen</div>
            <div className="mm-inspector-row">
              <button
                type="button"
                className="mm-btn mm-btn--sm mm-btn--tonal"
                onClick={() => onPickImage(node.id)}
              >
                <IconImage size={14} />
                <span>Bild</span>
              </button>
              {isTouchDevice() && (
                <button
                  type="button"
                  className="mm-btn mm-btn--sm mm-btn--tonal"
                  onClick={() => onPickCamera(node.id)}
                >
                  <IconCamera size={14} />
                  <span>Kamera</span>
                </button>
              )}
              <button
                type="button"
                className="mm-btn mm-btn--sm mm-btn--tonal"
                onClick={() => onNewSketch(node.id)}
              >
                <IconBrush size={14} />
                <span>Skizze</span>
              </button>
            </div>
            {node.attachments.length > 0 && (
              <div className="mm-inspector-thumbs">
                {node.attachments.map((att) => {
                  const isSketch =
                    att.type === 'sketch' || att.mimeType === 'image/svg+xml';
                  return (
                    <div key={att.id} className="mm-inspector-thumb-card">
                      <button
                        type="button"
                        className={`mm-inspector-thumb-img-btn${isSketch ? ' is-sketch' : ''}`}
                        onClick={() => onOpenAttachment(node.id, att)}
                      >
                        <img
                          src={assetUrl(doc.id, att.filename, att.createdAt)}
                          alt={att.alt || att.filename}
                        />
                      </button>
                      <div className="mm-inspector-thumb-actions">
                        {att.type === 'sketch' && (
                          <button
                            type="button"
                            className="mm-icon-btn mm-icon-btn--sm"
                            aria-label="Skizze weiterbearbeiten"
                            title="Weiterbearbeiten"
                            onClick={() => onEditSketch(node.id, att)}
                          >
                            <IconBrush size={13} />
                          </button>
                        )}
                        <button
                          type="button"
                          className="mm-icon-btn mm-icon-btn--sm"
                          aria-label="Anhang löschen"
                          title="Löschen"
                          onClick={() => onDeleteAttachment(node.id, att)}
                        >
                          <IconTrash size={13} />
                        </button>
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </section>

          {/* Etappe 4: Paperless-ngx Dokumente */}
          <section className="mm-inspector-section">
            <div className="mm-inspector-label-row">
              <span className="mm-inspector-label">Paperless-Dokumente</span>
              <button
                type="button"
                className="mm-text-btn"
                onClick={() => onOpenPaperless(node.id)}
              >
                <IconDocument size={14} />
                <span>Verknüpfen</span>
              </button>
            </div>
            {node.paperlessLinks.length === 0 ? (
              <div className="mm-inspector-muted">Keine Dokumente verknüpft</div>
            ) : (
              <ul className="mm-inspector-links">
                {node.paperlessLinks.map((pl) => (
                  <li key={pl.documentId} className="mm-inspector-link-item">
                    <PaperlessAnchor
                      documentId={pl.documentId}
                      className="mm-inspector-link-main"
                    >
                      <span className="mm-inspector-link-target">
                        {pl.title}
                      </span>
                      {(pl.correspondent || pl.documentType) && (
                        <span className="mm-inspector-link-label">
                          {[pl.correspondent, pl.documentType]
                            .filter(Boolean)
                            .join(' · ')}
                        </span>
                      )}
                    </PaperlessAnchor>
                    <PaperlessAnchor
                      documentId={pl.documentId}
                      className="mm-icon-btn mm-icon-btn--sm"
                      aria-label="In Paperless öffnen"
                      title="In Paperless öffnen"
                    >
                      <IconExternalLink size={13} />
                    </PaperlessAnchor>
                    <button
                      type="button"
                      className="mm-icon-btn mm-icon-btn--sm"
                      aria-label="Verknüpfung entfernen"
                      title="Entfernen"
                      onClick={() => onRemovePaperlessLink(node.id, pl.documentId)}
                    >
                      <IconTrash size={14} />
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </section>

          <section className="mm-inspector-section">
            <div className="mm-inspector-label-row">
              <span className="mm-inspector-label">Querverbindungen</span>
              <button
                type="button"
                className="mm-text-btn"
                onClick={() => onStartConnect(node.id)}
              >
                <IconLink size={14} />
                <span>Neu</span>
              </button>
            </div>
            {relatedLinks.length === 0 ? (
              <div className="mm-inspector-muted">Keine Querverbindungen</div>
            ) : (
              <ul className="mm-inspector-links">
                {relatedLinks.map((link) => {
                  const otherId = link.fromId === node.id ? link.toId : link.fromId;
                  const otherNode = doc.nodes[otherId];
                  return (
                    <li key={link.id} className="mm-inspector-link-item">
                      <button
                        type="button"
                        className="mm-inspector-link-main"
                        title={`Zu „${otherNode?.text || 'Knoten'}“ springen`}
                        onClick={() => onJumpToNode(otherId)}
                      >
                        <span className="mm-inspector-link-target">
                          {link.fromId === node.id ? '→ ' : '← '}
                          {otherNode?.text || 'Knoten'}
                        </span>
                        {link.label && (
                          <span className="mm-inspector-link-label">{link.label}</span>
                        )}
                      </button>
                      <button
                        type="button"
                        className="mm-icon-btn mm-icon-btn--sm"
                        aria-label="Beschriftung bearbeiten"
                        title="Beschriftung bearbeiten"
                        onClick={() => onEditCrossLink(link)}
                      >
                        <IconEdit size={14} />
                      </button>
                      <button
                        type="button"
                        className="mm-icon-btn mm-icon-btn--sm"
                        aria-label="Querverbindung entfernen"
                        title="Entfernen"
                        onClick={() => onDeleteCrossLink(link.id)}
                      >
                        <IconTrash size={14} />
                      </button>
                    </li>
                  );
                })}
              </ul>
            )}
          </section>

          <section className="mm-inspector-section mm-inspector-meta">
            <div>Erstellt: {formatDateTime(node.createdAt)}</div>
            <div>Geändert: {formatDateTime(node.updatedAt)}</div>
          </section>
        </div>
      )}
    </aside>
  );
}
