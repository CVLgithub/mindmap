import {
  FORMAT_VERSION,
  ID_PATTERN,
  NODE_COLOR_IDS,
  type MindmapDocument,
  type MindmapNode,
  type NodeColorId,
} from './types.js';

export interface ValidationResult {
  valid: boolean;
  errors: string[];
}

const VALID_COLORS = new Set<string>(NODE_COLOR_IDS);
const VALID_SIDES = new Set<string>(['left', 'right', 'center']);
const VALID_DIRECTIONS = new Set<string>(['balanced', 'right']);
const VALID_ATTACHMENT_TYPES = new Set<string>(['image', 'sketch']);
const SAFE_FILENAME_PATTERN = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,254}$/;

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function isFiniteNumber(value: unknown): value is number {
  return typeof value === 'number' && Number.isFinite(value);
}

function isIsoString(value: unknown): value is string {
  return typeof value === 'string' && value.length > 0 && !Number.isNaN(Date.parse(value));
}

function isValidColor(value: unknown): value is NodeColorId | null {
  return value === null || (typeof value === 'string' && VALID_COLORS.has(value));
}

export function validateDocument(input: unknown): ValidationResult {
  const errors: string[] = [];

  if (!isPlainObject(input)) {
    return { valid: false, errors: ['Document must be a JSON object.'] };
  }

  if (input.formatVersion !== FORMAT_VERSION) {
    errors.push(`formatVersion must be ${FORMAT_VERSION}.`);
  }

  if (typeof input.id !== 'string' || !ID_PATTERN.test(input.id)) {
    errors.push('Document id is invalid.');
  }

  if (typeof input.title !== 'string') {
    errors.push('Document title must be a string.');
  }

  if (!isIsoString(input.createdAt)) {
    errors.push('Document createdAt must be a valid ISO timestamp.');
  }

  if (!isIsoString(input.updatedAt)) {
    errors.push('Document updatedAt must be a valid ISO timestamp.');
  }

  if (typeof input.revision !== 'number' || !Number.isInteger(input.revision) || input.revision < 1) {
    errors.push('Document revision must be an integer >= 1.');
  }

  if (!isPlainObject(input.layout)) {
    errors.push('Document layout must be an object.');
  } else {
    if (typeof input.layout.direction !== 'string' || !VALID_DIRECTIONS.has(input.layout.direction)) {
      errors.push('layout.direction must be "balanced" or "right".');
    }
    if (!isFiniteNumber(input.layout.horizontalGap) || input.layout.horizontalGap < 0) {
      errors.push('layout.horizontalGap must be a finite number >= 0.');
    }
    if (!isFiniteNumber(input.layout.verticalGap) || input.layout.verticalGap < 0) {
      errors.push('layout.verticalGap must be a finite number >= 0.');
    }
  }

  if (typeof input.rootId !== 'string' || !ID_PATTERN.test(input.rootId)) {
    errors.push('Document rootId is invalid.');
  }

  if (!isPlainObject(input.nodes)) {
    errors.push('Document nodes must be an object map.');
    return { valid: false, errors };
  }

  const nodesMap = input.nodes as Record<string, unknown>;
  const nodeIds = Object.keys(nodesMap);
  const rootId = typeof input.rootId === 'string' ? input.rootId : '';

  if (!Object.prototype.hasOwnProperty.call(nodesMap, rootId)) {
    errors.push(`rootId "${rootId}" does not exist in nodes.`);
  }

  const validatedNodes = new Map<string, MindmapNode>();

  for (const key of nodeIds) {
    if (!ID_PATTERN.test(key)) {
      errors.push(`Node key "${key}" violates ID rules.`);
      continue;
    }

    const rawNode = nodesMap[key];
    if (!isPlainObject(rawNode)) {
      errors.push(`Node "${key}" must be an object.`);
      continue;
    }

    if (rawNode.id !== key) {
      errors.push(`Node "${key}" has mismatched id "${String(rawNode.id)}".`);
    }

    if (key === rootId) {
      if (rawNode.parentId !== null) {
        errors.push(`Root node "${key}" must have parentId === null.`);
      }
    } else if (typeof rawNode.parentId !== 'string' || !ID_PATTERN.test(rawNode.parentId)) {
      errors.push(`Non-root node "${key}" must have a valid parentId.`);
    } else if (!Object.prototype.hasOwnProperty.call(nodesMap, rawNode.parentId)) {
      errors.push(`Node "${key}" references missing parentId "${rawNode.parentId}".`);
    }

    if (!Array.isArray(rawNode.childIds)) {
      errors.push(`Node "${key}" childIds must be an array.`);
    } else {
      const seenChildren = new Set<string>();
      for (const childId of rawNode.childIds) {
        if (typeof childId !== 'string' || !ID_PATTERN.test(childId)) {
          errors.push(`Node "${key}" contains invalid childId "${String(childId)}".`);
          continue;
        }
        if (childId === key) {
          errors.push(`Node "${key}" cannot be its own child.`);
        }
        if (seenChildren.has(childId)) {
          errors.push(`Node "${key}" contains duplicate childId "${childId}".`);
        }
        seenChildren.add(childId);
        if (!Object.prototype.hasOwnProperty.call(nodesMap, childId)) {
          errors.push(`Node "${key}" references missing child "${childId}".`);
        }
      }
    }

    if (typeof rawNode.text !== 'string') {
      errors.push(`Node "${key}" text must be a string.`);
    }

    if (!isValidColor(rawNode.color)) {
      errors.push(`Node "${key}" has invalid color.`);
    }

    if (typeof rawNode.collapsed !== 'boolean') {
      errors.push(`Node "${key}" collapsed must be a boolean.`);
    }

    if (rawNode.side !== undefined && (typeof rawNode.side !== 'string' || !VALID_SIDES.has(rawNode.side))) {
      errors.push(`Node "${key}" has invalid side.`);
    }

    if (rawNode.task !== null) {
      if (!isPlainObject(rawNode.task) || typeof rawNode.task.checked !== 'boolean') {
        errors.push(`Node "${key}" task must be null or { checked: boolean }.`);
      }
    }

    if (
      !isPlainObject(rawNode.position) ||
      !isFiniteNumber(rawNode.position.x) ||
      !isFiniteNumber(rawNode.position.y)
    ) {
      errors.push(`Node "${key}" position must have finite x and y.`);
    }

    if (rawNode.manualPosition !== undefined && typeof rawNode.manualPosition !== 'boolean') {
      errors.push(`Node "${key}" manualPosition must be a boolean.`);
    }

    if (
      !isPlainObject(rawNode.size) ||
      !isFiniteNumber(rawNode.size.width) ||
      rawNode.size.width <= 0 ||
      !isFiniteNumber(rawNode.size.height) ||
      rawNode.size.height <= 0
    ) {
      errors.push(`Node "${key}" size must have positive finite width and height.`);
    }

    if (!Array.isArray(rawNode.attachments)) {
      errors.push(`Node "${key}" attachments must be an array.`);
    } else {
      for (const att of rawNode.attachments) {
        if (!isPlainObject(att)) {
          errors.push(`Node "${key}" contains invalid attachment entry.`);
          continue;
        }
        if (typeof att.id !== 'string' || !ID_PATTERN.test(att.id)) {
          errors.push(`Node "${key}" attachment has invalid id.`);
        }
        if (typeof att.type !== 'string' || !VALID_ATTACHMENT_TYPES.has(att.type)) {
          errors.push(`Node "${key}" attachment has invalid type.`);
        }
        if (
          typeof att.filename !== 'string' ||
          !SAFE_FILENAME_PATTERN.test(att.filename) ||
          att.filename.includes('..')
        ) {
          errors.push(`Node "${key}" attachment has invalid filename.`);
        }
        if (typeof att.mimeType !== 'string' || att.mimeType.length === 0) {
          errors.push(`Node "${key}" attachment must have non-empty mimeType.`);
        }
        if (att.width !== undefined && (!isFiniteNumber(att.width) || att.width <= 0)) {
          errors.push(`Node "${key}" attachment width must be positive.`);
        }
        if (att.height !== undefined && (!isFiniteNumber(att.height) || att.height <= 0)) {
          errors.push(`Node "${key}" attachment height must be positive.`);
        }
        if (att.alt !== undefined && typeof att.alt !== 'string') {
          errors.push(`Node "${key}" attachment alt must be a string.`);
        }
        if (!isIsoString(att.createdAt)) {
          errors.push(`Node "${key}" attachment createdAt must be a valid ISO timestamp.`);
        }
      }
    }

    if (!Array.isArray(rawNode.paperlessLinks)) {
      errors.push(`Node "${key}" paperlessLinks must be an array.`);
    } else {
      for (const link of rawNode.paperlessLinks) {
        if (!isPlainObject(link)) {
          errors.push(`Node "${key}" contains invalid paperlessLink entry.`);
          continue;
        }
        if (
          typeof link.documentId !== 'number' ||
          !Number.isInteger(link.documentId) ||
          link.documentId <= 0
        ) {
          errors.push(`Node "${key}" paperlessLink documentId must be a positive integer.`);
        }
        if (typeof link.title !== 'string') {
          errors.push(`Node "${key}" paperlessLink title must be a string.`);
        }
        if (
          link.correspondent !== undefined &&
          link.correspondent !== null &&
          typeof link.correspondent !== 'string'
        ) {
          errors.push(`Node "${key}" paperlessLink correspondent must be string or null.`);
        }
        if (
          link.documentType !== undefined &&
          link.documentType !== null &&
          typeof link.documentType !== 'string'
        ) {
          errors.push(`Node "${key}" paperlessLink documentType must be string or null.`);
        }
      }
    }

    if (rawNode.note !== undefined && typeof rawNode.note !== 'string') {
      errors.push(`Node "${key}" note must be a string.`);
    }

    if (!isIsoString(rawNode.createdAt)) {
      errors.push(`Node "${key}" createdAt must be a valid ISO timestamp.`);
    }

    if (!isIsoString(rawNode.updatedAt)) {
      errors.push(`Node "${key}" updatedAt must be a valid ISO timestamp.`);
    }

    validatedNodes.set(key, rawNode as unknown as MindmapNode);
  }

  // Verify bidirectional parentId <-> childIds consistency
  const listedByParent = new Set<string>();
  for (const [id, node] of validatedNodes) {
    if (!Array.isArray(node.childIds)) continue;
    for (const childId of node.childIds) {
      if (validatedNodes.get(childId)?.parentId === id) listedByParent.add(childId);
    }
  }
  for (const [id, node] of validatedNodes) {
    if (Array.isArray(node.childIds)) {
      for (const childId of node.childIds) {
        const child = validatedNodes.get(childId);
        if (child && child.parentId !== id) {
          errors.push(
            `Inconsistent parent/child link: "${id}" lists "${childId}" as child, but child.parentId is "${String(child.parentId)}".`,
          );
        }
      }
    }

    if (node.parentId !== null) {
      const parent = validatedNodes.get(node.parentId);
      if (parent && Array.isArray(parent.childIds) && !listedByParent.has(id)) {
        errors.push(
          `Inconsistent parent/child link: "${id}" has parentId "${node.parentId}", but parent.childIds does not include "${id}".`,
        );
      }
    }
  }

  // Verify acyclicity and full reachability from rootId
  if (validatedNodes.has(rootId)) {
    const visited = new Set<string>();
    const active = new Set<string>();
    // With its own stack, a long chain would be too much for recursion
    const open: Array<{ id: string; childIds: string[]; next: number }> = [];

    const enter = (id: string): void => {
      if (active.has(id)) {
        errors.push(`Cycle detected involving node "${id}".`);
        return;
      }
      if (visited.has(id)) {
        errors.push(`Node "${id}" is reachable via multiple paths.`);
        return;
      }
      visited.add(id);
      active.add(id);
      const childIds = validatedNodes.get(id)?.childIds;
      open.push({ id, childIds: Array.isArray(childIds) ? childIds : [], next: 0 });
    };

    enter(rootId);
    while (open.length > 0) {
      const current = open[open.length - 1]!;
      if (current.next < current.childIds.length) {
        const childId = current.childIds[current.next++]!;
        if (validatedNodes.has(childId)) enter(childId);
      } else {
        active.delete(current.id);
        open.pop();
      }
    }

    for (const id of validatedNodes.keys()) {
      if (!visited.has(id)) {
        errors.push(`Node "${id}" is unreachable from rootId "${rootId}" (disconnected or cyclic).`);
      }
    }
  }

  // Validate crossLinks
  if (!Array.isArray(input.crossLinks)) {
    errors.push('Document crossLinks must be an array.');
  } else {
    const seenLinkIds = new Set<string>();
    for (const rawLink of input.crossLinks) {
      if (!isPlainObject(rawLink)) {
        errors.push('CrossLink entry must be an object.');
        continue;
      }
      if (typeof rawLink.id !== 'string' || !ID_PATTERN.test(rawLink.id)) {
        errors.push(`CrossLink has invalid id "${String(rawLink.id)}".`);
      } else if (seenLinkIds.has(rawLink.id)) {
        errors.push(`Duplicate crossLink id "${rawLink.id}".`);
      } else {
        seenLinkIds.add(rawLink.id);
      }

      if (typeof rawLink.fromId !== 'string' || !Object.prototype.hasOwnProperty.call(nodesMap, rawLink.fromId)) {
        errors.push(`CrossLink references missing fromId "${String(rawLink.fromId)}".`);
      }
      if (typeof rawLink.toId !== 'string' || !Object.prototype.hasOwnProperty.call(nodesMap, rawLink.toId)) {
        errors.push(`CrossLink references missing toId "${String(rawLink.toId)}".`);
      }
      if (typeof rawLink.fromId === 'string' && rawLink.fromId === rawLink.toId) {
        errors.push(`CrossLink "${String(rawLink.id)}" cannot link a node to itself.`);
      }
      if (typeof rawLink.label !== 'string') {
        errors.push(`CrossLink "${String(rawLink.id)}" label must be a string.`);
      }
      if (!isValidColor(rawLink.color)) {
        errors.push(`CrossLink "${String(rawLink.id)}" has invalid color.`);
      }
    }
  }

  return { valid: errors.length === 0, errors };
}

export function assertValidDocument(input: unknown): asserts input is MindmapDocument {
  const result = validateDocument(input);
  if (!result.valid) {
    throw new Error(`Invalid MindmapDocument: ${result.errors.join('; ')}`);
  }
}
