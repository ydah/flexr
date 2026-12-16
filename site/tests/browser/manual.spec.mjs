import { expect, test } from '@playwright/test';
import { readFileSync } from 'node:fs';

const version = readFileSync(new URL('../../../lib/flexr/version.rb', import.meta.url), 'utf8')
  .match(/VERSION = "([^"]+)"/)[1];

test('links the documentation index to a numbered single-page manual', async ({ page }) => {
  await page.goto('/flexr/');
  await page.getByRole('link', { name: 'Flexr Reference Manual', exact: true }).click();
  await expect(page).toHaveURL(/\/flexr\/manual\.html$/);
  await expect(page.locator('h1')).toHaveText('Flexr Reference Manual');
  await expect(page.locator('main')).toContainText(`Version ${version}`);
  await page.locator('.manual-contents summary').click();
  const chapters = page.locator('.manual-contents > ol > li');
  await expect(chapters).toHaveCount(17);
  await expect(page.locator('main h2 .secno')).toHaveText(Array.from({ length: 17 }, (_, i) => String(i + 1)));
  await expect(page.locator('#from-rubygems .secno')).toHaveText('2.1');
  await expect(page.locator('#interface .secno')).toHaveText('12.1');
  const links = await page.locator('.manual-contents a').evaluateAll(items => items.map(a => [a.hash, a.textContent]));
  const headings = await page.locator('main h2 a, main h3 a').evaluateAll(items => items.map(a => [a.hash, a.textContent]));
  expect(links).toEqual(headings);
  expect(await page.locator('main a[href^="#"]').evaluateAll(items =>
    items.filter(a => !document.getElementById(a.hash.slice(1))).map(a => a.hash)
  )).toEqual([]);
  await page.locator('.manual-contents a[href="#rule-files"]').click();
  await expect(page.locator('main #rule-files')).toBeInViewport();
  await page.getByRole('link', { name: 'Documentation index' }).click();
  await expect(page.locator('h1').first()).toHaveText('Flexr');
  await page.getByRole('link', { name: 'Development documents' }).click();
  await page.getByRole('link', { name: 'Scanner tables', exact: true }).click();
  await expect(page.locator('h1').first()).toHaveText('Scanner tables');
});

test('keeps the manual readable on a narrow screen in both themes', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/flexr/manual.html');
  const backgrounds = new Set();
  for (const colorScheme of ['light', 'dark']) {
    await page.emulateMedia({ colorScheme });
    await page.evaluate(() => localStorage.removeItem('rdoc-theme'));
    await page.reload();
    await expect(page.locator('main pre').first()).toBeVisible();
    expect(await page.locator('.navbar-brand').evaluate(el => el.scrollWidth <= el.clientWidth)).toBe(true);
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(360);
    backgrounds.add(await page.locator('html').evaluate(el => getComputedStyle(el).backgroundColor));
  }
  expect(backgrounds.size).toBe(2);
});

test('keeps the same navigation and theme across the site', async ({ page }) => {
  await page.goto('/flexr/');
  const sidebar = page.getByRole('navigation', { name: 'Main', exact: true });
  await expect(sidebar).toBeVisible();
  await page.locator('#theme-toggle').click();
  const theme = await page.locator('html').getAttribute('data-theme');
  for (const [label, path] of [
    ['Reference manual', 'manual.html'], ['Getting started', 'learn/getting-started/'],
    ['Development', 'development/'], ['Playground', 'playground/'], ['Documentation index', '']
  ]) {
    await sidebar.getByRole('link', { name: label, exact: true }).click();
    await expect(page).toHaveURL('/flexr/' + path);
    await expect(page.locator('.navbar-brand')).toHaveText('Flexr Documentation');
    await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
    await expect(sidebar.getByRole('link', { name: label, exact: true })).toHaveAttribute('aria-current', 'page');
  }
});

test('keeps maintainer records readable in the documentation site', async ({ page }) => {
  await page.goto('/flexr/development/');
  for (const name of ['Architecture decisions', 'Implementation records', 'Internals', 'Performance log', 'Release procedure', 'Contributing']) {
    await page.locator('main').getByRole('link', { name, exact: true }).click();
    await expect(page).toHaveURL(url => url.pathname.startsWith('/flexr/') && url.pathname !== '/flexr/development/');
    await expect(page.locator('main h1').first()).toBeVisible();
    await page.goBack();
  }
});

test('searches development notes and leaves slashes in the Playground editor', async ({ page }) => {
  await page.goto('/flexr/playground/');
  const editor = page.locator('#spec');
  await editor.fill('');
  await editor.pressSequentially('a/b');
  await expect(editor).toHaveValue('a/b');
  await page.locator('#search-field').pressSequentially('Incremental semantic tokens');
  await page.locator('#search-results-desktop a').first().click();
  await expect(page.locator('main h1')).toHaveText('Incremental semantic tokens');
  await page.locator('main').getByRole('link', { name: 'Implementation records', exact: true }).first().click();
  await expect(page).toHaveURL('/flexr/docs/implementations/');
});

test('keeps the old overview URL and mobile sidebar usable', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/flexr/overview/');
  await expect(page).toHaveURL('/flexr/');
  await page.getByRole('button', { name: 'Toggle sidebar' }).click();
  await page.locator('#navigation').getByText('Development', { exact: true }).click();
  await expect(page).toHaveURL('/flexr/development/');
  await expect(page.locator('main h1')).toBeVisible();
});
