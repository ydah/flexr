import { expect, test } from '@playwright/test';
import { readdirSync, readFileSync } from 'node:fs';

test('every repository document is reachable from the published index', () => {
  const home = new URL('https://ydah.github.io/flexr/');
  const pages = new Set(['index.html']);
  for (const file of pages) {
    const html = readFileSync(new URL('../../dist/' + file, import.meta.url), 'utf8');
    for (const [, href] of html.matchAll(/<a\s[^>]*?href="([^"]+)"/g)) {
      const url = new URL(href, new URL(file, home));
      if (!url.href.startsWith(home.href)) continue;
      const path = url.pathname.slice(home.pathname.length);
      pages.add(path.endsWith('/') || !path ? path + 'index.html' : path);
    }
  }
  for (const file of readdirSync(new URL('../../../docs/', import.meta.url), { recursive: true })) {
    if (!file.endsWith('.md')) continue;
    const path = file.replace(/README\.md$|\.md$/, match => match === '.md' ? '/' : '').toLowerCase();
    expect(pages, file).toContain('docs/' + path + 'index.html');
  }
});
