import { defineConfig } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';

export default defineConfig({
  plugins: [
    svelte({
      compilerOptions: {
        css: 'injected',
      },
    }),
  ],
  build: {
    outDir: '../server/priv/static/editor',
    emptyOutDir: true,
    target: 'es2022',
    lib: {
      entry: 'src/main.ts',
      name: 'AlexandriaEditor',
      formats: ['iife'],
      fileName: () => 'alexandria-editor.js',
    },
    rollupOptions: {
      output: {
        exports: 'named',
        assetFileNames: (assetInfo) => {
          if (assetInfo.name?.endsWith('.css')) return 'alexandria-editor.css';
          return '[name][extname]';
        },
      },
    },
  },
});
