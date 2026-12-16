import { defineConfig } from 'astro/config';

export default defineConfig({
  site: 'https://ydah.github.io',
  base: '/flexr',
  markdown: { syntaxHighlight: false },
  vite: { worker: { format: 'es' } },
  redirects: { '/overview': '/flexr/' }
});
