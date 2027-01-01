import * as path from 'node:path';
import { defineConfig, type Plugin } from 'vite';
import react from '@vitejs/plugin-react';
import { precompress } from './precompress';

function precompressed(): Plugin {
  let outDir = '';
  return {
    name: 'precompressed',
    apply: 'build',
    configResolved: (config) => void (outDir = path.resolve(config.root, config.build.outDir)),
    closeBundle: () => precompress(outDir),
  };
}

export default defineConfig({
  plugins: [react(), precompressed()],
  server: {
    port: 5173,
    host: true,
    proxy: {
      '/api': {
        target: 'http://127.0.0.1:8109',
        // The server compares it with the address of the page, see foreignPages.ts
        changeOrigin: false,
      },
    },
  },
  build: {
    target: ['es2020', 'safari15'],
    cssTarget: 'safari15',
    sourcemap: false,
    outDir: 'dist',
    emptyOutDir: true,
  },
});
