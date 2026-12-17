// @ts-check
import tailwindcss from '@tailwindcss/vite'
import { defineConfig } from 'astro/config'

export default defineConfig({
  site: 'https://furet.app',
  // Canonical URLs have no trailing slash; keeps sitemap and <link rel=canonical> identical.
  trailingSlash: 'never',
  server: { port: 5195 },
  vite: {
    plugins: [tailwindcss()],
  },
})
