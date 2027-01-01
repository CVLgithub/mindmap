import type { MindmapDocument } from '@mindmap/core';

export class InvalidIdError extends Error {
  readonly statusCode = 400;
  readonly code = 'invalid_id';

  constructor(message: string) {
    super(message);
    this.name = 'InvalidIdError';
  }
}

export class ValidationError extends Error {
  readonly statusCode = 400;
  readonly details: string[];

  /** `code` tells apps the reason, so that they can explain it in their own words. */
  constructor(
    message: string,
    details: string[] = [],
    readonly code = 'validation_error',
  ) {
    super(message);
    this.name = 'ValidationError';
    this.details = details;
  }
}

export class NotFoundError extends Error {
  readonly statusCode = 404;
  readonly code = 'not_found';

  constructor(message: string) {
    super(message);
    this.name = 'NotFoundError';
  }
}

export class AlreadyExistsError extends Error {
  readonly statusCode = 409;
  readonly code = 'already_exists';

  constructor(message: string) {
    super(message);
    this.name = 'AlreadyExistsError';
  }
}

export class ConflictError extends Error {
  readonly statusCode = 409;
  readonly code = 'conflict';
  readonly serverMap: MindmapDocument;
  readonly serverRevision: number;
  readonly expectedRevision: number;

  constructor(
    serverMap: MindmapDocument,
    expectedRevision: number,
  ) {
    super(
      `Revision conflict: expected ${expectedRevision}, server is at ${serverMap.revision}.`,
    );
    this.name = 'ConflictError';
    this.serverMap = serverMap;
    this.serverRevision = serverMap.revision;
    this.expectedRevision = expectedRevision;
  }
}

/** More than the process could work on without running out of memory. */
export class TooLargeForHeapError extends Error {
  readonly statusCode = 413;
  readonly code = 'too_large_for_memory';

  constructor() {
    super(
      'Das ist zu groß für den Speicher, den der Server hat. ' +
        'Verkleinere die Mindmap oder gib dem Server mehr Speicher.',
    );
    this.name = 'TooLargeForHeapError';
  }
}
