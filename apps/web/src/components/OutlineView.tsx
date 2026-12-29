import React, { useCallback, useLayoutEffect, useMemo, useRef, useState } from 'react';
import {
  getAllTaskProgress,
  type MindmapDocument,
  type MindmapNode,
  type NodeAttachment,
} from '@mindmap/core';
import {
  computeEffectiveColors,
  getBranchDotVar,
} from '../utils/format';
import type { ImageUpload } from '../state/useImageUploads';
import { indentTarget, outdentTarget } from '../state/treeSelection';
import { isWindowBlur } from '../utils/editorBlur';
import {
  applyFormulaSnippet,
  hasUnescapedDollar,
  type FormulaSnippet,
} from '../utils/math';
import { FormulaLivePreview, RichNodeText } from './RichNodeText';
import { FormulaToolbar } from './FormulaToolbar';
import {
  IconAddChild,
  IconCheck,
  IconCheckCircle,
  IconChevronDown,
  IconChevronRight,
  IconDocument,
  IconImage,
  IconIndent,
  IconOutdent,
  IconTrash,
} from './Icons';

interface OutlineRowItem {
  node: MindmapNode;
  depth: number;
}

export interface OutlineViewProps {
  doc: MindmapDocument;
  selectedNodeId: string | null;
  editingNodeId: string | null;
  /** Text the editor starts with, null: the text of the node, selected. */
  editingInitialText: string | null;
  sidebarOpen: boolean;
  inspectorOpen: boolean;
  isMobile: boolean;
  onSelectNode: (nodeId: string) => void;
  onStartEditing: (nodeId: string) => void;
  /** Returns false if the node was new, stayed empty and is gone again. */
  onCommitEdit: (nodeId: string, text: string) => boolean;
  onSaveDraft: (nodeId: string, text: string) => void;
  onEditDraftChange: (text: string) => void;
  onAddChild: (parentId: string) => void;
  onAddSibling: (nodeId: string) => void;
  onToggleChecked: (nodeId: string) => void;
  onToggleCollapse: (nodeId: string) => void;
  onMoveNode: (nodeId: string, newParentId: string, insertIndex?: number) => void;
  onDeleteNode: (nodeId: string) => void;
  uploads: ReadonlyMap<string, ImageUpload[]>;
  onOpenAttachment: (nodeId: string, attachment: NodeAttachment) => void;
}

export function OutlineView({
  doc,
  selectedNodeId,
  editingNodeId,
  editingInitialText,
  sidebarOpen,
  inspectorOpen,
  isMobile,
  onSelectNode,
  onStartEditing,
  onCommitEdit,
  onSaveDraft,
  onEditDraftChange,
  onAddChild,
  onAddSibling,
  onToggleChecked,
  onToggleCollapse,
  onMoveNode,
  onDeleteNode,
  uploads,
  onOpenAttachment,
}: OutlineViewProps): React.ReactElement {
  const [draft, setDraft] = useState('');
  const [showFormulaTools, setShowFormulaTools] = useState(false);
  const textareaRef = useRef<HTMLTextAreaElement | null>(null);
  const draftRef = useRef('');
  const committedRef = useRef(false);

  draftRef.current = draft;

  const effectiveColors = useMemo(() => computeEffectiveColors(doc), [doc]);
  const progressMap = useMemo(() => getAllTaskProgress(doc), [doc]);

  // Flatten visible tree in DFS pre-order with depth
  const rows = useMemo<OutlineRowItem[]>(() => {
    const out: OutlineRowItem[] = [];
    const visited = new Set<string>();
    const walk = (id: string, depth: number) => {
      if (visited.has(id)) return;
      visited.add(id);
      const node = doc.nodes[id];
      if (!node) return;
      out.push({ node, depth });
      if (node.collapsed) return;
      for (const cid of node.childIds) {
        walk(cid, depth + 1);
      }
    };
    walk(doc.rootId, 0);
    return out;
  }, [doc]);

  const updateDraft = useCallback(
    (text: string) => {
      draftRef.current = text;
      setDraft(text);
      onEditDraftChange(text);
    },
    [onEditDraftChange],
  );

  // Start editing only when the edited node changes. Re-running on document changes would reset the
  // draft while typing. Runs without a timer, so the very next key press lands in the field.
  useLayoutEffect(() => {
    if (!editingNodeId) {
      setShowFormulaTools(false);
      return;
    }
    const startText = editingInitialText ?? doc.nodes[editingNodeId]?.text ?? '';
    committedRef.current = false;
    updateDraft(startText);
    setShowFormulaTools(hasUnescapedDollar(startText));

    const ta = textareaRef.current;
    if (!ta) return;
    // Set the value directly: the state update above only reaches the field after the selection is made
    ta.value = startText;
    ta.focus();
    if (editingInitialText === null) ta.select();
    ta.style.height = 'auto';
    ta.style.height = `${ta.scrollHeight}px`;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [editingNodeId]);

  const commit = useCallback(
    (nodeId: string, value: string): boolean => {
      if (committedRef.current) return false;
      committedRef.current = true;
      return onCommitEdit(nodeId, value);
    },
    [onCommitEdit],
  );

  const handleIndent = (node: MindmapNode) => {
    const target = indentTarget(doc, node.id);
    if (target) onMoveNode(node.id, target.parentId, target.index);
  };

  const handleOutdent = (node: MindmapNode) => {
    const target = outdentTarget(doc, node.id);
    if (target) onMoveNode(node.id, target.parentId, target.index);
  };

  // Keep the selected row visible for arrow keys and search hits
  const pageRef = useRef<HTMLDivElement | null>(null);
  useLayoutEffect(() => {
    pageRef.current?.querySelector('.is-selected')?.scrollIntoView({ block: 'nearest' });
  }, [selectedNodeId]);

  const handleInsertSnippet = useCallback((snippet: FormulaSnippet) => {
    const ta = textareaRef.current;
    const current = draftRef.current;
    const selStart = ta ? ta.selectionStart : current.length;
    const selEnd = ta ? ta.selectionEnd : current.length;
    const { nextText, nextCursor } = applyFormulaSnippet(
      current,
      selStart,
      selEnd,
      snippet,
    );
    updateDraft(nextText);
    window.requestAnimationFrame(() => {
      const input = textareaRef.current;
      if (!input) return;
      input.focus();
      input.setSelectionRange(nextCursor, nextCursor);
      input.style.height = 'auto';
      input.style.height = `${input.scrollHeight}px`;
    });
  }, [updateDraft]);

  const containerClasses = [
    'mm-outline-page',
    !isMobile && sidebarOpen ? 'has-sidebar' : '',
    !isMobile && inspectorOpen ? 'has-inspector' : '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <div
      ref={pageRef}
      className={containerClasses}
      role="tree"
      aria-label={`Gliederung: ${doc.title}`}
      onMouseDown={(e) => {
        // Buttons in a row do not take the focus, so the keyboard keeps working on the selected row
        const onButton = e.target instanceof Element && e.target.closest('button');
        if (onButton && !editingNodeId) e.preventDefault();
      }}
    >
      <div className="mm-outline-inner">
        {rows.map(({ node, depth }) => {
          const isRoot = node.id === doc.rootId;
          const isSelected = selectedNodeId === node.id;
          const isEditing = editingNodeId === node.id;
          const hasChildren = node.childIds.length > 0;
          const color = effectiveColors.get(node.id) ?? null;
          const progress = progressMap.get(node.id) ?? { done: 0, total: 0 };
          const allDone = progress.total > 0 && progress.done === progress.total;
          const indentPx = Math.min(depth, 6) * (isMobile ? 16 : 24);

          const canIndent = indentTarget(doc, node.id) !== null;
          const canOutdent = outdentTarget(doc, node.id) !== null;

          return (
            <div
              key={node.id}
              className={`mm-outline-row${isSelected ? ' is-selected' : ''}${isRoot ? ' mm-outline-row--root' : ''}${node.task?.checked ? ' is-done' : ''}`}
              style={{ paddingLeft: `${indentPx + 10}px` }}
              role="treeitem"
              aria-level={depth + 1}
              aria-selected={isSelected}
              aria-expanded={hasChildren ? !node.collapsed : undefined}
              onClick={() => onSelectNode(node.id)}
            >
              <div className="mm-outline-row-main">
                {/* Collapse arrow */}
                <button
                  type="button"
                  className={`mm-outline-chevron${hasChildren ? '' : ' is-empty'}`}
                  disabled={!hasChildren}
                  aria-label={node.collapsed ? 'Ausklappen' : 'Einklappen'}
                  onClick={(e) => {
                    e.stopPropagation();
                    if (hasChildren) onToggleCollapse(node.id);
                  }}
                >
                  {hasChildren ? (
                    node.collapsed ? (
                      <IconChevronRight size={15} />
                    ) : (
                      <IconChevronDown size={15} />
                    )
                  ) : null}
                </button>

                {/* Branch color dot */}
                {!isRoot && (
                  <span
                    className="mm-outline-dot"
                    style={{ backgroundColor: getBranchDotVar(color) }}
                    aria-hidden="true"
                  />
                )}

                {/* Checkbox (if task) */}
                {node.task !== null && (
                  <button
                    type="button"
                    className={`mm-node-checkbox${node.task.checked ? ' is-checked' : ''}`}
                    aria-label={
                      node.task.checked
                        ? 'Aufgabe als unerledigt markieren'
                        : 'Aufgabe abhaken'
                    }
                    onClick={(e) => {
                      e.stopPropagation();
                      onToggleChecked(node.id);
                    }}
                  >
                    <span className="mm-node-checkbox-box">
                      {node.task.checked && <IconCheck size={11} />}
                    </span>
                  </button>
                )}

                {/* Node text / Inline editor */}
                <div
                  className="mm-outline-content"
                  onClick={(e) => {
                    e.stopPropagation();
                    if (!isEditing) {
                      onSelectNode(node.id);
                      onStartEditing(node.id);
                    }
                  }}
                >
                  {isEditing ? (
                    <div className="mm-outline-editor">
                      <textarea
                        ref={textareaRef}
                        className="mm-outline-textarea"
                        value={draft}
                        rows={1}
                        aria-label="Knotentext bearbeiten"
                        onClick={(e) => e.stopPropagation()}
                        onChange={(e) => {
                          updateDraft(e.target.value);
                          if (hasUnescapedDollar(e.target.value)) {
                            setShowFormulaTools(true);
                          }
                          e.target.style.height = 'auto';
                          e.target.style.height = `${e.target.scrollHeight}px`;
                        }}
                        onBlur={(e) => {
                          if (isWindowBlur(e.currentTarget)) onSaveDraft(node.id, draftRef.current);
                          else commit(node.id, draftRef.current);
                        }}
                        onKeyDown={(e) => {
                          e.stopPropagation();
                          if (e.key === 'Escape') {
                            e.preventDefault();
                            commit(node.id, draftRef.current);
                          } else if (e.key === 'Enter' && !e.shiftKey) {
                            e.preventDefault();
                            if (commit(node.id, draftRef.current)) onAddSibling(node.id);
                          } else if (e.key === 'Tab') {
                            e.preventDefault();
                            // The editor stays open while the row moves, so a new row can be
                            // indented before it has any text
                            if (e.shiftKey) {
                              handleOutdent(node);
                            } else if (canIndent) {
                              handleIndent(node);
                            } else {
                              onAddChild(node.id); // commits this text first
                            }
                          }
                        }}
                      />
                      {hasUnescapedDollar(draft) && (
                        <FormulaLivePreview draft={draft} compact />
                      )}
                      <div
                        className="mm-outline-formula-row"
                        onMouseDown={(e) => e.preventDefault()}
                        onPointerDown={(e) => e.preventDefault()}
                      >
                        <button
                          type="button"
                          className={`mm-formula-fx-toggle${showFormulaTools ? ' is-active' : ''}`}
                          onClick={() => setShowFormulaTools((v) => !v)}
                        >
                          fx
                        </button>
                        {showFormulaTools && (
                          <FormulaToolbar compact onInsert={handleInsertSnippet} />
                        )}
                      </div>
                    </div>
                  ) : (
                    <RichNodeText text={node.text} placeholder="Neuer Knoten" />
                  )}

                  {/* Attachments & Paperless chips visible in Outline */}
                  {!isEditing &&
                    (node.attachments.length > 0 ||
                      node.paperlessLinks.length > 0 ||
                      uploads.has(node.id)) && (
                      <div className="mm-outline-chips">
                        {node.attachments.map((att) => (
                          <button
                            key={att.id}
                            type="button"
                            className="mm-node-chip"
                            onClick={(e) => {
                              e.stopPropagation();
                              onOpenAttachment(node.id, att);
                            }}
                          >
                            <IconImage size={12} />
                            <span className="mm-node-chip-text">
                              {att.alt || (att.type === 'sketch' ? 'Skizze' : 'Bild')}
                            </span>
                          </button>
                        ))}
                        {uploads.get(node.id)?.map((upload) => (
                          <button
                            key={upload.id}
                            type="button"
                            className="mm-node-chip"
                            aria-disabled={!upload.failed}
                            onClick={(e) => {
                              e.stopPropagation();
                              if (upload.failed) upload.retry();
                            }}
                          >
                            <IconImage size={12} />
                            <span className="mm-node-chip-text">
                              {upload.failed ? 'Nicht hochgeladen · Erneut versuchen' : 'Lädt hoch…'}
                            </span>
                          </button>
                        ))}
                        {node.paperlessLinks.map((pl) => (
                          <a
                            key={pl.documentId}
                            href={`https://paperless.pi/documents/${pl.documentId}/details`}
                            target="_blank"
                            rel="noopener noreferrer"
                            className="mm-node-chip mm-node-chip--doc"
                            onClick={(e) => e.stopPropagation()}
                          >
                            <IconDocument size={12} />
                            <span className="mm-node-chip-text">{pl.title}</span>
                          </a>
                        ))}
                      </div>
                    )}
                  {/* Mobile-only compact action bar below text on selected row */}
                  {isMobile && isSelected && !isEditing && (
                    <div
                      className="mm-outline-actions--mobile"
                      onClick={(e) => e.stopPropagation()}
                    >
                      <button
                        type="button"
                        className="mm-outline-act-btn"
                        onClick={() => onAddChild(node.id)}
                        aria-label="Kind hinzufügen"
                      >
                        <IconAddChild size={16} />
                        <span>Kind</span>
                      </button>
                      <button
                        type="button"
                        className="mm-outline-act-btn"
                        onClick={() => onToggleChecked(node.id)}
                        aria-label="Aufgabe umschalten"
                      >
                        <IconCheckCircle size={16} />
                        <span>Erledigt</span>
                      </button>
                      {!isRoot && canOutdent && (
                        <button
                          type="button"
                          className="mm-outline-act-btn"
                          onClick={() => handleOutdent(node)}
                          aria-label="Ausrücken"
                        >
                          <IconOutdent size={15} />
                        </button>
                      )}
                      {!isRoot && canIndent && (
                        <button
                          type="button"
                          className="mm-outline-act-btn"
                          onClick={() => handleIndent(node)}
                          aria-label="Einrücken"
                        >
                          <IconIndent size={15} />
                        </button>
                      )}
                      {!isRoot && (
                        <button
                          type="button"
                          className="mm-outline-act-btn mm-outline-act-btn--danger"
                          onClick={() => onDeleteNode(node.id)}
                          aria-label="Knoten löschen"
                        >
                          <IconTrash size={15} />
                        </button>
                      )}
                    </div>
                  )}
                </div>

                {/* Progress pill */}
                {progress.total > 0 && (
                  <span
                    className={`mm-progress-pill${allDone ? ' mm-progress-pill--done' : ''}`}
                    aria-label={`${progress.done} von ${progress.total} erledigt`}
                  >
                    {allDone && <IconCheck size={10} />}
                    <span>
                      {progress.done}/{progress.total}
                    </span>
                  </span>
                )}

                {/* Quick row actions */}
                <div className="mm-outline-actions" onClick={(e) => e.stopPropagation()}>
                  <button
                    type="button"
                    className="mm-outline-act-btn"
                    onClick={() => onAddChild(node.id)}
                    aria-label="Kind hinzufügen"
                    title="Kind hinzufügen"
                  >
                    <IconAddChild size={16} />
                  </button>
                  <button
                    type="button"
                    className="mm-outline-act-btn"
                    onClick={() => onToggleChecked(node.id)}
                    aria-label="Aufgabe umschalten"
                    title="Erledigt umschalten"
                  >
                    <IconCheckCircle size={16} />
                  </button>
                  {!isRoot && canOutdent && (
                    <button
                      type="button"
                      className="mm-outline-act-btn"
                      onClick={() => handleOutdent(node)}
                      aria-label="Ausrücken"
                      title="Ausrücken (⇧Tab)"
                    >
                      <IconOutdent size={15} />
                    </button>
                  )}
                  {!isRoot && canIndent && (
                    <button
                      type="button"
                      className="mm-outline-act-btn"
                      onClick={() => handleIndent(node)}
                      aria-label="Einrücken"
                      title="Einrücken (Tab)"
                    >
                      <IconIndent size={15} />
                    </button>
                  )}
                  {!isRoot && (
                    <button
                      type="button"
                      className="mm-outline-act-btn mm-outline-act-btn--danger"
                      onClick={() => onDeleteNode(node.id)}
                      aria-label="Knoten löschen"
                      title="Löschen"
                    >
                      <IconTrash size={15} />
                    </button>
                  )}
                </div>
              </div>
            </div>
          );
        })}
      </div>
    </div>
  );
}
