import React from 'react';
import type { CrossLink, MindmapDocument, MindmapNode, NodeColorId } from '@mindmap/core';
import { BRANCH_COLORS, formatDateTime } from '../utils/format';
import {
  IconClose,
  IconCollapse,
  IconExpand,
  IconLink,
  IconTrash,
} from './Icons';

interface InspectorPanelProps {
  open: boolean;
  doc: MindmapDocument;
  node: MindmapNode | null;
  onClose: () => void;
  onSetColor: (nodeId: string, color: NodeColorId | null) => void;
  onToggleTask: (nodeId: string) => void;
  onToggleChecked: (nodeId: string) => void;
  onToggleCollapse: (nodeId: string) => void;
  onSetNote: (nodeId: string, note: string) => void;
  onStartConnect: (nodeId: string) => void;
  onEditCrossLink: (link: CrossLink) => void;
  onDeleteCrossLink: (linkId: string) => void;
}

export function InspectorPanel({
  open,
  doc,
  node,
  onClose,
  onSetColor,
  onToggleTask,
  onToggleChecked,
  onToggleCollapse,
  onSetNote,
  onStartConnect,
  onEditCrossLink,
  onDeleteCrossLink,
}: InspectorPanelProps): React.ReactElement {
  const isRoot = Boolean(node && node.id === doc.rootId);
  const relatedLinks = node
    ? doc.crossLinks.filter((l) => l.fromId === node.id || l.toId === node.id)
    : [];

  return (
    <aside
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

      {!node ? (
        <div className="mm-inspector-empty">
          Wähle einen Knoten aus, um Farbe, Aufgabe, Notiz und Verbindungen zu bearbeiten.
        </div>
      ) : (
        <div className="mm-inspector-body">
          <div className="mm-inspector-node-name">{node.text || 'Leerer Knoten'}</div>

          {!isRoot && (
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
          )}

          <section className="mm-inspector-section">
            <div className="mm-inspector-label">Aufgabe</div>
            <div className="mm-inspector-row">
              <button
                type="button"
                className={`mm-btn mm-btn--sm ${node.task ? 'mm-btn--primary' : 'mm-btn--tonal'}`}
                onClick={() => onToggleTask(node.id)}
              >
                {node.task ? 'Checkbox aktiv' : 'Checkbox aktivieren'}
              </button>
              {node.task && (
                <button
                  type="button"
                  className="mm-btn mm-btn--sm mm-btn--tonal"
                  onClick={() => onToggleChecked(node.id)}
                >
                  {node.task.checked ? 'Als offen' : 'Abhaken'}
                </button>
              )}
            </div>
          </section>

          {node.childIds.length > 0 && (
            <section className="mm-inspector-section">
              <div className="mm-inspector-label">Teilbaum</div>
              <button
                type="button"
                className="mm-btn mm-btn--sm mm-btn--tonal"
                onClick={() => onToggleCollapse(node.id)}
              >
                {node.collapsed ? <IconExpand size={15} /> : <IconCollapse size={15} />}
                <span>{node.collapsed ? 'Ausklappen' : 'Einklappen'}</span>
              </button>
            </section>
          )}

          <section className="mm-inspector-section">
            <label htmlFor="mm-inspector-note" className="mm-inspector-label">
              Notiz
            </label>
            <textarea
              id="mm-inspector-note"
              className="mm-inspector-textarea"
              rows={5}
              value={node.note ?? ''}
              onChange={(e) => onSetNote(node.id, e.target.value)}
              placeholder="Notiz zum Knoten…"
            />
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
                        onClick={() => onEditCrossLink(link)}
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
                        aria-label="Querverbindung löschen"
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
