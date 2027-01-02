export {
  DEFAULT_LAYOUT,
  FORMAT_VERSION,
  ID_PATTERN,
  NODE_COLOR_IDS,
  type CrossLink,
  type LayoutDirection,
  type LayoutSettings,
  type MindmapDocument,
  type MindmapNode,
  type NavigationDirection,
  type NodeAttachment,
  type NodeColorId,
  type NodeSide,
  type NodeTask,
  type PaperlessLink,
  type Point,
  type Rect,
  type Size,
  type TaskProgress,
} from './types.js';

export { MAX_DEPTH, TooDeepError, assertNotTooDeep, getDepth } from './depth.js';

export { generateId, isValidId, slugifyTitle } from './ids.js';

export {
  assertValidDocument,
  validateDocument,
  type ValidationResult,
} from './validation.js';

export {
  computeLayout,
  doRectsOverlap,
  estimateNodeSize,
  getNodeBounds,
  type SizeEstimateOptions,
} from './layout.js';

export {
  MAX_CROSS_LINK_LABEL,
  addChild,
  addCrossLink,
  addSibling,
  computeEffectiveColors,
  createMindmap,
  crossLinkLabelAfterEdit,
  deleteNode,
  duplicateSubtree,
  findNextNodeByDirection,
  getAllTaskProgress,
  getEffectiveNodeColor,
  getHiddenDescendantCount,
  getSubtreeIds,
  getTaskProgress,
  getVisibleNodeIds,
  hasManualPositions,
  isDescendant,
  moveNode,
  removeCrossLink,
  renameMap,
  renameNode,
  pickNextBranchColor,
  reorderSibling,
  resetLayout,
  resetNodePosition,
  setLayoutOptions,
  setMapTitle,
  setNodeColor,
  setNodeNote,
  setNodePosition,
  setNodeSize,
  setNodeSizes,
  setNodeTask,
  toggleCollapse,
  toggleNodeTask,
  toggleTaskChecked,
  updateCrossLink,
  type AddChildOptions,
  type AddCrossLinkOptions,
  type AddSiblingOptions,
  type CreateMindmapOptions,
  type MoveNodeOptions,
  type RenameNodeOptions,
  type ResetNodePositionOptions,
  type SetNodePositionOptions,
  type UpdateCrossLinkPatch,
} from './operations.js';

export { DEFAULT_HISTORY_LIMIT, HistoryStack } from './history.js';

export { generateMarkdown } from './markdown.js';

export {
  PHYSICS_FORMULA_SNIPPETS,
  hasMath,
  parseMathSegments,
  type FormulaSnippet,
  type FormulaSnippetGroup,
  type MathSegment,
  type MathSegmentType,
} from './math.js';

export {
  exportToFreeplaneXml,
  importFromFreeplaneXml,
} from './importExport.js';
export { parseMarkdownToMindmap, type ImportOptions } from './importMarkdown.js';
export { summarizeDocument, type DocumentSummary } from './summary.js';
export { parseTextLines, type TextLine } from './textLines.js';
export { withWholeCharacters, withWholeCharactersInside } from './wholeCharacters.js';
export {
  formatCrossLinkAccessibleLabel,
  formatNodeAccessibleLabel,
  getNodeSiblingPosition,
  readableNodeText,
  type NodeAccessibleOptions,
} from './accessibility.js';

export {
  CROSS_LINK_DIRECTION_HYSTERESIS,
  CROSS_LINK_HANDLE_RADIUS_PT,
  CROSS_LINK_HIT_TOLERANCE_PT,
  CROSS_LINK_SIDE_HYSTERESIS,
  CROSS_LINK_TOUCH_HIT_TOLERANCE_PT,
  bezierDerivative,
  bezierExactBounds,
  bezierPoint,
  bezierSvgPath,
  computeCrossLinkPreview,
  computeCrossLinkRoutes,
  distancePointToBezier,
  hitTestCrossLinkHandle,
  hitTestCrossLinks,
  rectOfNode,
  validateCrossLinkReconnect,
  type BezierCurveData,
  type ComputeCrossLinkRoutesOptions,
  type CrossLinkEnd,
  type CrossLinkInput,
  type CrossLinkPreferredSides,
  type CrossLinkReconnectReason,
  type CrossLinkReconnectValidation,
  type CrossLinkRoute,
  type PortSide,
} from './crossLinks.js';
