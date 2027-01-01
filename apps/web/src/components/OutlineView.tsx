import React, {
  forwardRef,
  useCallback,
  useImperativeHandle,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  formatNodeAccessibleLabel,
  getAllTaskProgress,
  getNodeSiblingPosition,
  type MindmapDocument,
  type MindmapNode,
  type NodeAttachment,
} from '@mindmap/core';
import { isComposing } from '../utils/isComposing';
import { isSearchShortcut } from '../utils/shortcutKeys';
import {
  computeEffectiveColors,
  extractNoteLinks,
  formatNotePreview,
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
import { visibleBottom, watchVisibleArea } from '../utils/screen';
import { FormulaLivePreview, RichNodeText } from './RichNodeText';
import { FormulaToolbar } from './FormulaToolbar';
import { PaperlessAnchor } from './PaperlessAnchor';
import {
  IconAddChild,
  IconArrowDown,
  IconArrowUp,
  IconCheck,
  IconCheckCircle,
  IconChevronDown,
  IconChevronRight,
  IconClose,
  IconDocument,
  IconExternalLink,
  IconImage,
  IconIndent,
  IconNote,
  IconOutdent,
  IconTrash,
} from './Icons';

interface OutlineRowItem {
  node: MindmapNode;
  depth: number;
}

const smoothly = (): ScrollBehavior =>
  window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth';

function scrollToRow(page: HTMLElement, selector: string): void {
  page.querySelector(selector)?.scrollIntoView({ block: 'nearest', behavior: smoothly() });
}

/** Removes the extra room at the end of the list. Rows shown there move down first, without a jump. */
function giveRoomBack(page: HTMLElement): void {
  const room = page.style.getPropertyValue('--mm-outline-room');
  if (!room) return;
  const { scrollTop, scrollHeight } = page;
  page.style.removeProperty('--mm-outline-room');
  const end = page.scrollHeight - page.clientHeight;
  if (scrollTop <= end || page.scrollHeight === scrollHeight) return;
  page.style.setProperty('--mm-outline-room', room);
  page.scrollTop = scrollTop;
  page.scrollTo({ top: end, behavior: smoothly() });
  window.setTimeout(() => {
    // Unless the next row is being edited already
    if (!page.querySelector('.is-editing')) page.style.removeProperty('--mm-outline-room');
  }, 450);
}

/** Until then the on-screen keyboard is there, and the list moves only once. */
const KEYBOARD_WAIT_MS = 350;
/** Between the edited row and what is below it. */
const ROW_GAP = 12;

export interface OutlineViewHandle {
  insertFormulaSnippet: (snippet: FormulaSnippet) => void;
}

export interface OutlineViewProps {
  doc: MindmapDocument;
  selectedNodeId: string | null;
  editingNodeId: string | null;
  /** Text the editor starts with, null: the text of the node, selected. */
  editingInitialText: string | null;
  connectFromId: string | null;
  sidebarOpen: boolean;
  inspectorOpen: boolean;
  isMobile: boolean;
  /** Bars above the keyboard on the iPhone. */
  editorStackRef: React.RefObject<HTMLDivElement>;
  onSelectNode: (nodeId: string) => void;
  onCompleteConnect: (targetNodeId: string) => void;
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

export const OutlineView = forwardRef<OutlineViewHandle, OutlineViewProps>(function OutlineView({
  doc,
  selectedNodeId,
  editingNodeId,
  editingInitialText,
  connectFromId,
  sidebarOpen,
  inspectorOpen,
  isMobile,
  editorStackRef,
  onSelectNode,
  onCompleteConnect,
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
}, handleRef) {
  const [draft, setDraft] = useState('');
  const [showFormulaTools, setShowFormulaTools] = useState(false);
  const [expandedNotes, setExpandedNotes] = useState<Set<string>>(() => new Set());
  const textareaRef = useRef<HTMLTextAreaElement | null>(null);
  const draftRef = useRef('');
  const committedRef = useRef(false);

  const toggleNoteExpanded = useCallback((nodeId: string) => {
    setExpandedNotes((prev) => {
      const next = new Set(prev);
      if (next.has(nodeId)) next.delete(nodeId);
      else next.add(nodeId);
      return next;
    });
  }, []);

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
    ta.focus({ preventScroll: true });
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
    if (isMobile && editingNodeId) return;
    pageRef.current?.querySelector('.is-selected')?.scrollIntoView({ block: 'nearest' });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selectedNodeId]);

  // Keyboard and bars cover the end of the list: leave as much room there and bring the row above them
  const editing = editingNodeId !== null;
  useLayoutEffect(() => {
    const page = pageRef.current;
    if (!page || !editing) return;
    let settled = false;
    const makeRoom = () => {
      if (!settled) return;
      const covered = editorStackRef.current?.getBoundingClientRect().top ?? visibleBottom();
      if (!isMobile && covered >= window.innerHeight) return;
      page.style.setProperty('--mm-outline-room', `${window.innerHeight - covered + ROW_GAP}px`);
      scrollToRow(page, '.is-editing');
    };
    // The row grows with its text, the bars with the formula preview
    const observer = new ResizeObserver(makeRoom);
    observer.observe(page.firstElementChild!);
    const settle = () => {
      settled = true;
      // The bars are rendered after this view, so they are not there yet when editing starts
      if (editorStackRef.current) observer.observe(editorStackRef.current);
      makeRoom();
    };
    const timer = window.setTimeout(settle, KEYBOARD_WAIT_MS);
    const stopWatching = watchVisibleArea(settle);
    return () => {
      window.clearTimeout(timer);
      stopWatching();
      observer.disconnect();
      giveRoomBack(page);
    };
  }, [editing, editorStackRef, isMobile]);

  // The next row while the keyboard is open. In a pause of typing, because every letter stops the scroll
  useLayoutEffect(() => {
    const page = pageRef.current;
    if (!editingNodeId || !page?.style.getPropertyValue('--mm-outline-room')) return;
    const timer = window.setTimeout(() => scrollToRow(page, '.is-editing'), 80);
    return () => window.clearTimeout(timer);
  }, [draft, editingNodeId]);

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
      input.focus({ preventScroll: true });
      input.setSelectionRange(nextCursor, nextCursor);
      input.style.height = 'auto';
      input.style.height = `${input.scrollHeight}px`;
    });
  }, [updateDraft]);

  useImperativeHandle(handleRef, () => ({ insertFormulaSnippet: handleInsertSnippet }), [
    handleInsertSnippet,
  ]);

  const containerClasses = [
    'mm-outline-page',
    !isMobile && sidebarOpen ? 'has-sidebar' : '',
    !isMobile && inspectorOpen ? 'has-inspector' : '',
    connectFromId ? 'is-connecting' : '',
  ]
    .filter(Boolean)
    .join(' ');

  return (
    <div
      ref={pageRef}
      className={containerClasses}
      role="tree"
      tabIndex={0}
      aria-label={`Gliederung: ${doc.title}`}
      aria-activedescendant={
        selectedNodeId && rows.some((r) => r.node.id === selectedNodeId)
          ? `mm-outline-node-${selectedNodeId}`
          : undefined
      }
      onMouseDown={(e) => {
        // Buttons in a row do not take the focus, so the keyboard keeps working on the selected row
        const onButton = e.target instanceof Element && e.target.closest('button');
        if (onButton && !editingNodeId) e.preventDefault();
        if (!editingNodeId && !(e.target instanceof Element && e.target.closest('input, textarea'))) {
          pageRef.current?.focus({ preventScroll: true });
        }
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
          const hasNote = Boolean(node.note && node.note.trim().length > 0);
          const isNoteExpanded = hasNote && expandedNotes.has(node.id);
          const noteLinks = isNoteExpanded ? extractNoteLinks(node.note) : [];
          const ariaLabel = formatNodeAccessibleLabel(doc, node.id, { progress });
          const { posInSet, setSize } = getNodeSiblingPosition(doc, node.id);
          const parent = node.parentId ? doc.nodes[node.parentId] : null;
          const siblingIndex = parent ? parent.childIds.indexOf(node.id) : -1;
          const canMoveUp = siblingIndex > 0;
          const canMoveDown = Boolean(
            parent && siblingIndex !== -1 && siblingIndex < parent.childIds.length - 1,
          );

          return (
            <div
              key={node.id}
              id={`mm-outline-node-${node.id}`}
              className={`mm-outline-row${isSelected ? ' is-selected' : ''}${isEditing ? ' is-editing' : ''}${isRoot ? ' mm-outline-row--root' : ''}${node.task?.checked ? ' is-done' : ''}${connectFromId === node.id ? ' is-connect-source' : ''}`}
              style={{ paddingLeft: `${indentPx + 10}px` }}
              role="treeitem"
              aria-label={ariaLabel}
              aria-level={depth + 1}
              aria-posinset={posInSet}
              aria-setsize={setSize}
              aria-selected={isSelected}
              aria-expanded={hasChildren ? !node.collapsed : undefined}
              aria-checked={node.task ? node.task.checked : undefined}
              onClick={() => {
                if (connectFromId) {
                  if (connectFromId !== node.id) onCompleteConnect(node.id);
                  return;
                }
                onSelectNode(node.id);
              }}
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
                        ? 'Als offen markieren'
                        : 'Als erledigt markieren'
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
                    if (connectFromId) {
                      e.stopPropagation();
                      if (connectFromId !== node.id) onCompleteConnect(node.id);
                      return;
                    }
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
                          if (isSearchShortcut(e)) return;
                          e.stopPropagation();
                          if (isComposing(e)) return;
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
                      {/* On the iPhone both are in the bar above the keyboard */}
                      {!isMobile && hasUnescapedDollar(draft) && (
                        <FormulaLivePreview draft={draft} compact />
                      )}
                      {!isMobile && (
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
                      )}
                    </div>
                  ) : (
                    <RichNodeText text={node.text} placeholder="Neuer Knoten" />
                  )}

                  {!isEditing && isNoteExpanded && node.note && (
                    <div
                      className="mm-outline-note-box"
                      onClick={(e) => e.stopPropagation()}
                    >
                      <div className="mm-outline-note-text">
                        <RichNodeText text={node.note} />
                      </div>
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
                    </div>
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
                          <React.Fragment key={upload.id}>
                            <button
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
                            {upload.failed && (
                              <button
                                type="button"
                                className="mm-node-chip"
                                aria-label="Bild verwerfen"
                                onClick={(e) => {
                                  e.stopPropagation();
                                  upload.dismiss();
                                }}
                              >
                                <IconClose size={12} />
                                <span className="mm-node-chip-text">Verwerfen</span>
                              </button>
                            )}
                          </React.Fragment>
                        ))}
                        {node.paperlessLinks.map((pl) => (
                          <PaperlessAnchor
                            key={pl.documentId}
                            documentId={pl.documentId}
                            className="mm-node-chip mm-node-chip--doc"
                            onClick={(e) => e.stopPropagation()}
                          >
                            <IconDocument size={12} />
                            <span className="mm-node-chip-text">{pl.title}</span>
                          </PaperlessAnchor>
                        ))}
                      </div>
                    )}
                </div>

                {/* Note toggle indicator */}
                {hasNote && (
                  <button
                    type="button"
                    className={`mm-outline-note-btn${isNoteExpanded ? ' is-open' : ''}`}
                    title={formatNotePreview(node.note) || 'Notiz anzeigen'}
                    aria-label={isNoteExpanded ? 'Notiz ausblenden' : 'Notiz anzeigen'}
                    aria-expanded={isNoteExpanded}
                    onClick={(e) => {
                      e.stopPropagation();
                      toggleNoteExpanded(node.id);
                    }}
                  >
                    <IconNote size={14} />
                  </button>
                )}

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
                    aria-label="Kind anlegen"
                    title="Kind anlegen"
                  >
                    <IconAddChild size={16} />
                  </button>
                  <button
                    type="button"
                    className="mm-outline-act-btn"
                    onClick={() => onToggleChecked(node.id)}
                    aria-label={node.task?.checked ? 'Als offen markieren' : 'Als erledigt markieren'}
                    title="Erledigt umschalten"
                  >
                    <IconCheckCircle size={16} />
                  </button>
                  {!isRoot && canMoveUp && parent && (
                    <button
                      type="button"
                      className="mm-outline-act-btn"
                      onClick={() => onMoveNode(node.id, parent.id, siblingIndex - 1)}
                      aria-label="Nach oben verschieben"
                      title="Nach oben"
                    >
                      <IconArrowUp size={15} />
                    </button>
                  )}
                  {!isRoot && canMoveDown && parent && (
                    <button
                      type="button"
                      className="mm-outline-act-btn"
                      onClick={() => onMoveNode(node.id, parent.id, siblingIndex + 1)}
                      aria-label="Nach unten verschieben"
                      title="Nach unten"
                    >
                      <IconArrowDown size={15} />
                    </button>
                  )}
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
});
