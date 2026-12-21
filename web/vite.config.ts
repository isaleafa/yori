import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'

export default defineConfig({
  plugins: [vue()],
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    rollupOptions: {
      output: {
        manualChunks: {
          vue: ['vue'],
          feedRich: ['./src/feedRich.ts'],
          inboxCore: ['./src/inbox.ts', './src/format.ts', './src/usage.ts'],
        },
      },
    },
  },
})
