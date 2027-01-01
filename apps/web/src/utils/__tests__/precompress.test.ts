import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { brotliDecompressSync, gunzipSync } from 'node:zlib';
import { expect, it } from 'vitest';
import { precompress } from '../../../precompress';

it('puts both variants next to text files, and only where that helps', async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-precompress-test-'));
  try {
    await fs.mkdir(path.join(dir, 'assets'));
    const text = 'const a = "ä";\n'.repeat(200);
    for (const name of ['index.html', 'assets/app.js', 'assets/font.woff2']) await fs.writeFile(path.join(dir, name), text);
    await fs.writeFile(path.join(dir, 'kurz.css'), 'a{}');
    await precompress(dir);
    expect((await fs.readdir(dir, { recursive: true })).sort()).toEqual([
      'assets', 'assets/app.js', 'assets/app.js.br', 'assets/app.js.gz', 'assets/font.woff2',
      'index.html', 'index.html.br', 'index.html.gz', 'kurz.css',
    ]);
    expect(brotliDecompressSync(await fs.readFile(path.join(dir, 'assets/app.js.br'))).toString()).toBe(text);
    expect(gunzipSync(await fs.readFile(path.join(dir, 'assets/app.js.gz'))).toString()).toBe(text);
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
});
