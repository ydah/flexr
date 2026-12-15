import { expect, test } from '@playwright/test';
import { readFileSync } from 'node:fs';

const version = readFileSync(new URL('../../../lib/flexr/version.rb', import.meta.url), 'utf8')
  .match(/VERSION = "([^"]+)"/)[1];

test('links the documentation index to a numbered single-page manual', async ({ page }) => {
  await page.goto('/flexr/');
  await page.getByRole('link', { name: 'Flexr Reference Manual', exact: true }).click();
  await expect(page).toHaveURL(/\/flexr\/manual\.html$/);
  await expect(page.locator('h1')).toHaveText('Flexr Reference Manual');
  await expect(page.locator('header')).toContainText(`Version ${version}`);
  const chapters = page.locator('nav.toc > ol > li');
  await expect(chapters).toHaveCount(17);
  await expect(page.locator('main h2 .secno')).toHaveText(Array.from({ length: 17 }, (_, i) => String(i + 1)));
  await expect(page.locator('#from-rubygems .secno')).toHaveText('2.1');
  await expect(page.locator('#interface .secno')).toHaveText('12.1');
  const links = await page.locator('nav.toc a').evaluateAll(items => items.map(a => [a.hash, a.textContent]));
  const headings = await page.locator('main h2 a, main h3 a').evaluateAll(items => items.map(a => [a.hash, a.textContent]));
  expect(links).toEqual(headings);
  expect(await page.locator('a[href^="#"]').evaluateAll(items =>
    items.filter(a => !document.getElementById(a.hash.slice(1))).map(a => a.hash)
  )).toEqual([]);
  await page.locator('nav a[href="#rule-files"]').click();
  await expect(page.locator('main #rule-files')).toBeInViewport();
  await page.getByRole('link', { name: 'Documentation index' }).click();
  await expect(page.locator('h1').first()).toHaveText('Flexr');
  await page.getByRole('link', { name: 'Scanner tables', exact: true }).click();
  await expect(page.locator('h1').first()).toHaveText('Scanner tables');
});

test('keeps the manual readable on a narrow screen in both themes', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto('/flexr/manual.html');
  const backgrounds = new Set();
  for (const colorScheme of ['light', 'dark']) {
    await page.emulateMedia({ colorScheme });
    await expect(page.locator('main pre').first()).toBeVisible();
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(360);
    backgrounds.add(await page.locator('html').evaluate(el => getComputedStyle(el).backgroundColor));
  }
  expect(backgrounds.size).toBe(2);
});
