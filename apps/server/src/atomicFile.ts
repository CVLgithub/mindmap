import { randomBytes } from 'node:crypto';
import type { Dirent } from 'node:fs';
import * as fs from 'node:fs/promises';
import * as path from 'node:path';

const codeOf = (error: unknown): string => (error as NodeJS.ErrnoException).code ?? '';

/** File systems that cannot sync a folder say one of these. Everything else is a real error. */
const CANNOT_SYNC_FOLDERS = new Set(['EINVAL', 'ENOTSUP', 'EOPNOTSUPP', 'ENOSYS']);

/**
 * A new, renamed or moved file is only safe from a power failure once its folder is on disk as well. Call
 * before telling anybody that something is saved.
 */
export async function syncFolder(dir: string): Promise<void> {
  const handle = await fs.open(dir, 'r');
  try {
    await handle.sync();
  } catch (error) {
    if (!CANNOT_SYNC_FOLDERS.has(codeOf(error))) throw error;
  } finally {
    await handle.close();
  }
}

/** Creates a folder whose parent exists already or is created with it. */
export async function makeFolder(dir: string): Promise<void> {
  const firstNew = await fs.mkdir(dir, { recursive: true });
  if (firstNew !== undefined) await syncFolder(path.dirname(firstNew));
}

const temporaryName = (name: string): string => `.${name}.tmp.${process.pid}.${randomBytes(6).toString('hex')}`;
/** Exactly what `temporaryName` makes. */
const TEMPORARY_NAME = /^\.[a-zA-Z0-9][a-zA-Z0-9._-]*\.tmp\.\d+\.[0-9a-f]{12}$/;
export const isTemporaryName = (name: string): boolean => TEMPORARY_NAME.test(name);
/** Another server may still be writing into the same folder, e.g. one that is being replaced. */
const ABANDONED_AFTER_MS = 60 * 60 * 1000;
export const isAbandoned = ({ mtimeMs }: { mtimeMs: number }, now = Date.now()): boolean =>
  now - mtimeMs >= ABANDONED_AFTER_MS;

/**
 * Removes the temporary files a crash has left directly in `dir`. Returns how many, and all other entries.
 * Never anything else, and nothing a link points to. What cannot be removed stays without an error.
 */
export async function removeAbandoned(dir: string, now = Date.now()): Promise<{ removed: number; others: Dirent[] }> {
  const entries = await fs.readdir(dir, { withFileTypes: true }).catch(() => []);
  const others: Dirent[] = [];
  let removed = 0;
  for (const entry of entries) {
    if (!entry.isFile() || !isTemporaryName(entry.name)) {
      others.push(entry);
      continue;
    }
    const file = path.join(dir, entry.name);
    const stat = await fs.lstat(file).catch(() => null);
    if (!stat?.isFile() || !isAbandoned(stat, now)) continue;
    await fs.unlink(file).then(() => (removed += 1), () => {});
  }
  return { removed, others };
}

/** Writes the content next to `filePath` and waits until it is on disk. */
async function writeTemporary(filePath: string, content: string | Uint8Array): Promise<string> {
  const tmpPath = path.join(path.dirname(filePath), temporaryName(path.basename(filePath)));
  const handle = await fs.open(tmpPath, 'wx', 0o644);
  try {
    try {
      await handle.writeFile(content);
      await handle.sync();
    } finally {
      await handle.close();
    }
    return tmpPath;
  } catch (error) {
    await fs.unlink(tmpPath).catch(() => {});
    throw error;
  }
}

/**
 * Replaces files of one folder, each of them atomically and in the given order: temporary file -> fsync ->
 * rename -> fsync of the folder. At any moment every file is completely the old or completely the new one.
 * `mayReplace` is asked right before the first rename, when everything slow is done. Returns its answer.
 */
export async function writeFilesAtomic(
  files: Array<[filePath: string, content: string | Uint8Array]>,
  mayReplace: () => Promise<boolean> = async () => true,
): Promise<boolean> {
  const written = await Promise.allSettled(files.map(([filePath, content]) => writeTemporary(filePath, content)));
  const temporary = written.map((result) => (result.status === 'fulfilled' ? result.value : null));
  try {
    for (const result of written) if (result.status === 'rejected') throw result.reason;
    if (!(await mayReplace())) return false;
    for (const [i, [filePath]] of files.entries()) {
      await fs.rename(temporary[i]!, filePath);
      temporary[i] = null;
    }
    await syncFolder(path.dirname(files[0]![0]));
    return true;
  } finally {
    for (const tmpPath of temporary) if (tmpPath) await fs.unlink(tmpPath).catch(() => {});
  }
}

export async function writeFileAtomic(filePath: string, content: string | Uint8Array): Promise<void> {
  await writeFilesAtomic([[filePath, content]]);
}

/** A file that arrives piece by piece, before it is clear whether it is wanted and what its name will be. */
export class StagedFile {
  private constructor(private readonly tmpPath: string) {}

  /**
   * Writes everything into a temporary file in `dir` and waits until it is on disk. Reads `source` to its end
   * even if writing fails, so that whoever sends it can receive the error.
   */
  static async receive(dir: string, source: AsyncIterable<Uint8Array> | Uint8Array[]): Promise<StagedFile> {
    const tmpPath = path.join(dir, temporaryName('upload'));
    let failure: { error: unknown } | null = null;
    const attempt = async (run: () => Promise<unknown>): Promise<void> => {
      if (!failure) await run().catch((error: unknown) => void (failure = { error }));
    };

    let handle: fs.FileHandle | undefined;
    await attempt(async () => (handle = await fs.open(tmpPath, 'wx', 0o644)));
    try {
      for await (const chunk of source) {
        await attempt(() => handle!.writeFile(chunk));
      }
      await attempt(() => handle!.sync());
    } catch (error) {
      failure = { error };
    }
    await handle?.close().catch((error: unknown) => void (failure ??= { error }));
    const staged = new StagedFile(tmpPath);
    if (!failure) return staged;
    await staged.discard();
    throw (failure as { error: unknown }).error;
  }

  /**
   * Gives the file its name in the same folder and waits until that is on disk as well. Returns false if it is
   * no longer there, because the folder was moved.
   */
  async moveTo(filePath: string): Promise<boolean> {
    try {
      await fs.rename(this.tmpPath, filePath);
    } catch (error) {
      if (codeOf(error) === 'ENOENT') return false;
      throw error;
    }
    await syncFolder(path.dirname(filePath));
    return true;
  }

  /** Does nothing if it was moved. */
  async discard(): Promise<void> {
    await fs.unlink(this.tmpPath).catch(() => {});
  }
}

/** Copies a file so that the copy is safe on disk. The folder is up to the caller. */
export async function copyFileSynced(from: string, to: string): Promise<void> {
  await fs.copyFile(from, to);
  const handle = await fs.open(to, 'r');
  try {
    await handle.sync();
  } finally {
    await handle.close();
  }
}

/** Why a second name for the same file may be impossible. The file system or its rules do not allow it. */
const CANNOT_LINK = new Set(['EPERM', 'EACCES', 'EXDEV', 'EMLINK', 'EINVAL', 'ENOTSUP', 'EOPNOTSUPP', 'ENOSYS']);

/** Gives a file a second name. Returns false if that is impossible here, then it has to be copied. */
export async function linkFile(from: string, to: string): Promise<boolean> {
  try {
    await fs.link(from, to);
  } catch (error) {
    if (CANNOT_LINK.has(codeOf(error))) return false;
    throw error;
  }
  // The second name of a symbolic link would still point to the file behind it
  if (!(await fs.lstat(to)).isSymbolicLink()) return true;
  await fs.unlink(to);
  return false;
}
