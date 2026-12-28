import { ID_PATTERN } from './types.js';

let fallbackCounter = 0;

export function isValidId(value: unknown): value is string {
  return typeof value === 'string' && ID_PATTERN.test(value);
}

export function generateId(prefix = 'n'): string {
  const safePrefix = prefix.replace(/[^a-zA-Z0-9]/g, '') || 'id';
  const maybeCrypto = (
    globalThis as { crypto?: { randomUUID?: () => string } }
  ).crypto;

  if (maybeCrypto && typeof maybeCrypto.randomUUID === 'function') {
    const raw = maybeCrypto.randomUUID().replace(/-/g, '').slice(0, 12);
    return `${safePrefix}_${raw}`;
  }

  fallbackCounter = (fallbackCounter + 1) % 0xffff;
  const ts = Date.now().toString(36);
  const rand = Math.random().toString(36).slice(2, 8);
  const seq = fallbackCounter.toString(36);
  return `${safePrefix}_${ts}${rand}${seq}`;
}

export function slugifyTitle(title: string, fallback = 'mindmap'): string {
  const replaced = title
    .trim()
    .toLowerCase()
    .replace(/ä/g, 'ae')
    .replace(/ö/g, 'oe')
    .replace(/ü/g, 'ue')
    .replace(/ß/g, 'ss')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 64);

  if (replaced.length > 0 && isValidId(replaced)) {
    return replaced;
  }

  return fallback;
}
