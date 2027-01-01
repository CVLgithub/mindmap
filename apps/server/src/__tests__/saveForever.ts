/** Saves one map again and again until somebody kills this process. Says which revisions are saved. */
import { writeSync } from 'node:fs';
import { renameNode } from '@mindmap/core';
import { FileSystemStorage } from '../storage.js';

const storage = new FileSystemStorage(process.argv[2]!);
await storage.init();
for (;;) {
  const map = await storage.getMap('m');
  const saved = await storage.saveMap('m', renameNode(map, 'root', `Stand ${map.revision + 1}`), map.revision);
  writeSync(1, `${saved.revision}\n`);
}
