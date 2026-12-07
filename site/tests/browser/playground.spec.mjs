import { readFile } from 'node:fs/promises';
import { test, expect } from '@playwright/test';

const assets = JSON.parse(await readFile(new URL('../../public/playground-runtime/flexr.json', import.meta.url), 'utf8'));
const flexrVersion = assets.files['/app/lib/flexr/version.rb'].match(/VERSION = "([^"]+)"/)[1];

test('runs actual edited Ruby, steps the trace, draws the DFA, and restores a share link without running', async ({ page }, testInfo) => {
  const wasm = [];
  const errors = [];
  page.context().on('request', request => { if (request.url().endsWith('ruby.wasm')) wasm.push(request.url()); });
  page.on('pageerror', error => errors.push(error.message));
  await page.goto('/flexr/playground/');
  await expect(page.locator('#spec')).toContainText('');
  await expect(page.locator('#spec')).toHaveValue(/class Lexer/);
  await expect(page.locator('#flexr-version')).toBeHidden();
  expect(wasm).toHaveLength(0);
  const source = 'class Lexer < Flexr::Lexer\n emits :INT\n rule(/[0-9]+/) { emit :INT, text.to_i * 3 }\n rule(/ +/, skip: true)\nend';
  await page.locator('#spec').fill(source);
  await page.locator('#input').fill('12 2');
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('2 tokens, 3 steps', { timeout: 30_000 });
  await expect(page.getByText(`flexr ${flexrVersion}`, { exact: true })).toBeVisible();
  expect(JSON.parse(await page.locator('#tokens').textContent())).toEqual([['INT', 36], ['INT', 6]]);
  await expect(page.locator('#metrics')).toContainText('MiB Ruby download');
  console.log(`Playground measurement: ${await page.locator('#metrics').textContent()}; ${await page.evaluate(() => navigator.userAgent)}`);
  await page.getByRole('button', { name: 'Next step' }).click();
  await expect(page.locator('#decisions')).toContainText('"action": "skip"');
  await page.getByRole('button', { name: 'Draw DFA' }).click();
  await expect(page.locator('#graph svg')).toBeVisible({ timeout: 10_000 });
  await page.evaluate(() => window.scrollTo(0, 0));
  await page.screenshot({ path: testInfo.outputPath('playground-desktop.png') });
  await expect(page.locator('#generated')).toContainText('from lexer specification "/playground.flexr.rb".');
  await page.locator('#mode').selectOption('generated');
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('2 tokens, 3 steps', { timeout: 15_000 });
  expect(JSON.parse(await page.locator('#tokens').textContent())).toEqual([['INT', 36], ['INT', 6]]);
  await page.getByRole('button', { name: 'Copy share link' }).click();
  await expect(page.locator('#share-link')).toBeVisible();
  const link = await page.locator('#share-link').inputValue();
  const count = wasm.length;
  const shared = await page.context().newPage();
  await shared.goto(link);
  await expect(shared.locator('#spec')).toHaveValue(source);
  await expect(shared.locator('#status')).toContainText('Review it');
  await expect(shared.locator('#flexr-version')).toBeHidden();
  await expect(shared.locator('#mode')).toHaveValue('generated');
  await shared.setViewportSize({ width: 390, height: 844 });
  await shared.screenshot({ path: testInfo.outputPath('playground-mobile.png') });
  expect(await shared.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(391);
  expect(wasm).toHaveLength(count);
  expect(errors).toEqual([]);
});

test('runs generated JavaScript modules without loading Ruby', async ({ page }, testInfo) => {
  const runtimeRequests = [];
  const workers = [];
  const errors = [];
  page.on('request', request => {
    const { pathname } = new URL(request.url());
    if (pathname.includes('/playground-runtime/')) runtimeRequests.push(pathname);
  });
  page.on('worker', worker => workers.push(worker.url()));
  page.on('pageerror', error => errors.push(error.message));
  await page.goto('/flexr/playground/');
  expect(runtimeRequests).toEqual([]);

  await page.locator('#mode').selectOption('javascript');
  await page.locator('#preset').selectOption('toml');
  await expect(page.locator('#spec')).toHaveValue(/module TomlExample/);
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('3 tokens from the generated JavaScript module. Ruby was not loaded.');
  expect(JSON.parse(await page.locator('#tokens').textContent()).map(token => [token.type, token.start, token.end, token.value]))
    .toEqual([['NAME', 0, 5, 'title'], ['EQUAL', 6, 7, '='], ['STRING', 8, 15, '"flexr"']]);
  await expect(page.locator('#generated')).toContainText('// target: js');
  await expect(page.locator('#metrics')).toContainText('KiB JavaScript module');

  await page.locator('#preset').selectOption('json-example');
  await expect(page.locator('#spec')).toHaveValue(/module JsonExample/);
  await page.locator('#input').fill('{"前": [1, true]}');
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('9 tokens from the generated JavaScript module.');
  const json = JSON.parse(await page.locator('#tokens').textContent());
  expect(json[1]).toEqual({ type: 'STRING', value: '前', start: 1, end: 6, utf16: [1, 4] });
  expect(json[4]).toEqual({ type: 'NUMBER', value: 1, start: 9, end: 10, utf16: [7, 8] });
  expect(json[6]).toEqual({ type: 'TRUE', value: true, start: 12, end: 16, utf16: [10, 14] });

  await page.locator('#preset').selectOption('graphql');
  await expect(page.locator('#spec')).toHaveValue(/module GraphqlExample/);
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('12 tokens from the generated JavaScript module.');
  expect(JSON.parse(await page.locator('#tokens').textContent())[6]).toEqual({ type: 'NUMBER', value: '12', start: 17, end: 19, utf16: [17, 19] });

  await page.locator('#preset').selectOption('sql');
  await expect(page.locator('#spec')).toHaveValue(/module SqlExample/);
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('9 tokens from the generated JavaScript module.');
  expect(JSON.parse(await page.locator('#tokens').textContent())[0]).toEqual({ type: 'KEYWORD', value: 'SELECT', start: 0, end: 6, utf16: [0, 6] });
  await expect(page.locator('#diagnostics')).toHaveText('No diagnostics.');
  await page.screenshot({ path: testInfo.outputPath('playground-javascript.png') });

  await page.locator('#spec').fill(`${await page.locator('#spec').inputValue()}\n# edited`);
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('unedited JSON, TOML, GraphQL, or SQL example');

  expect(runtimeRequests.filter(pathname => /ruby\.wasm|flexr\.json/.test(pathname))).toEqual([]);
  expect(runtimeRequests).toEqual(expect.arrayContaining([
    '/flexr/playground-runtime/javascript.json',
    '/flexr/playground-runtime/javascript/toml.mjs',
    '/flexr/playground-runtime/javascript/json.mjs',
  ]));
  expect(runtimeRequests.filter(pathname => pathname.endsWith('.mjs')).sort())
    .toEqual(['graphql', 'json', 'sql', 'toml'].map(name => `/flexr/playground-runtime/javascript/${name}.mjs`));
  expect(workers).toEqual([]);
  expect(errors).toEqual([]);
});

test('shows source diagnostics and terminates runaway Ruby while the UI stays responsive', async ({ page }) => {
  await page.goto('/flexr/playground/');
  await page.locator('#spec').fill('class Lexer < Flexr::Lexer\n rule(/a\\Kb/, emit: :A)\nend');
  await page.locator('#input').fill('ab');
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#diagnostics')).toContainText('FLEXR-E014', { timeout: 30_000 });
  await expect(page.locator('#diagnostics')).toContainText('playground.flexr.rb:2:');
  await expect(page.getByText(`flexr ${flexrVersion}`, { exact: true })).toBeVisible();
  await page.locator('#spec').fill('loop {}\nclass Lexer < Flexr::Lexer\n rule(/a/, emit: :A)\nend');
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('Execution exceeded 5 seconds', { timeout: 15_000 });
  await expect(page.getByRole('button', { name: 'Run', exact: true })).toBeEnabled();
  await expect(page.getByText(`flexr ${flexrVersion}`, { exact: true })).toBeVisible();
});

test('prepares an issue draft from the run with its exact version and diagnostics', async ({ page }) => {
  await page.goto('/flexr/playground/');
  const prepare = page.getByRole('button', { name: 'Prepare issue draft' });
  await expect(prepare).toBeDisabled();
  const source = 'class ReportLexer < Flexr::Lexer\n rule(/a\\Kb/, emit: :A)\nend';
  await page.locator('#spec').fill(source);
  await page.locator('#input').fill('ab');
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#diagnostics')).toContainText('FLEXR-E014', { timeout: 30_000 });
  await page.locator('#input').fill('a later edit');
  await prepare.click();
  const link = page.getByRole('link', { name: 'Open GitHub issue form' });
  const url = new URL(await link.getAttribute('href'));
  expect(url.origin + url.pathname).toBe('https://github.com/ydah/flexr/issues/new');
  const body = url.searchParams.get('body');
  expect(body).toContain(`flexr ${flexrVersion}`);
  expect(body).toContain('class ReportLexer');
  expect(body).toContain('    ab\n');
  expect(body).toContain('FLEXR-E014');
  expect(body).not.toContain('a later edit');
  await expect(page.getByRole('textbox', { name: 'Issue draft' })).toHaveValue(body);
  await expect(page).toHaveURL(/\/flexr\/playground\/$/);
});

test('treats tokens and console text as text and disables worker network access', async ({ page }) => {
  await page.goto('/flexr/playground/');
  await page.locator('#spec').fill(`class Lexer < Flexr::Lexer
    rule(/a/) do
      require "js"
      emit :TEXT, "<img src=x onerror=alert(1)>"
      puts "<script>alert(1)</script>"
      raise "network enabled" unless JS.global[:fetch].typeof == "undefined"
    end
  end`);
  await page.locator('#input').fill('a');
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('1 token, 1 step', { timeout: 30_000 });
  await expect(page.locator('#tokens')).toContainText('<img src=x');
  await expect(page.locator('#tokens img')).toHaveCount(0);
  await expect(page.locator('#console script')).toHaveCount(0);
});

test('loads the actual TOML, GraphQL, and SQL example presets', async ({ page }) => {
  await page.goto('/flexr/playground/');
  for (const [name, namespace] of [['toml', 'TomlExample'], ['graphql', 'GraphqlExample'], ['sql', 'SqlExample']]) {
    await page.locator('#preset').selectOption(name);
    await expect(page.locator('#spec')).toHaveValue(new RegExp(`module ${namespace}`));
    await page.getByRole('button', { name: 'Run', exact: true }).click();
    await expect(page.locator('#status')).toContainText('steps. Ruby', { timeout: 30_000 });
    expect(JSON.parse(await page.locator('#tokens').textContent()).length).toBeGreaterThan(0);
  }
});

test('executes literal Unicode action values in runtime and generated modes', async ({ page }) => {
  await page.goto('/flexr/playground/');
  await page.locator('#spec').fill('class Lexer < Flexr::Lexer\n LABEL = "前"\n rule(/a/) { emit :TEXT, LABEL + "あ" }\n TRAILER = "後"\nend');
  await page.locator('#input').fill('a');
  for (const mode of ['runtime', 'generated']) {
    await page.locator('#mode').selectOption(mode);
    await page.getByRole('button', { name: 'Run', exact: true }).click();
    await expect(page.locator('#status')).toContainText('1 token, 1 step', { timeout: 30_000 });
    expect(JSON.parse(await page.locator('#tokens').textContent())).toEqual([['TEXT', '前あ']]);
  }
});

test('offers the absence preset from the packaged lexer examples', async ({ page }) => {
  await page.goto('/flexr/playground/');
  await page.getByRole('combobox', { name: 'Choose a playground preset' }).selectOption('absence');
  await expect(page.locator('#spec')).toHaveValue(/\(\?~/);
  await expect(page.locator('#input')).toHaveValue(/first.*second/);
});

test('loads the keyword table preset from the packaged lexer examples', async ({ page }) => {
  await page.goto('/flexr/playground/');
  await page.getByRole('combobox', { name: 'Choose a playground preset' }).selectOption('keywords');
  await expect(page.locator('#spec')).toHaveValue(/keywords %w\[if else end\]/);
  await expect(page.locator('#input')).toHaveValue('if iffy else end');
});


test('shows leading trivia from the comments and whitespace preset', async ({ page }) => {
  await page.goto('/flexr/playground/');
  await page.getByRole('combobox', { name: 'Choose a playground preset' }).selectOption('trivia');
  await expect(page.locator('#spec')).toHaveValue(/channel: :comment/);
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('2 tokens', { timeout: 30_000 });
  const [first] = JSON.parse(await page.locator('#tokens').textContent());
  expect(first.value).toBe('alpha');
  expect(first.leading_trivia.map(item => [item.channel, item.value])).toEqual([['comment', '# note'], ['whitespace', '\n']]);
});

test('runs the equal-length rule priority preset', async ({ page }) => {
  await page.goto('/flexr/playground/');
  await page.getByRole('combobox', { name: 'Choose a playground preset' }).selectOption('priority');
  await expect(page.locator('#spec')).toHaveValue(/priority: 10/);
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await expect(page.locator('#status')).toContainText('2 tokens', { timeout: 30_000 });
  expect(JSON.parse(await page.locator('#tokens').textContent())).toEqual([['IF', 'if'], ['IDENT', 'ifx']]);
});

for (const mode of ['runtime', 'generated']) {
  test(`runs the context presets in ${mode} mode`, async ({ page }) => {
    await page.goto('/flexr/playground/');
    const preset = page.getByRole('combobox', { name: 'Choose a playground preset' });
    const run = page.getByRole('button', { name: 'Run', exact: true });
    const status = page.locator('#status');
    const tokens = page.locator('#tokens');
    await page.locator('#mode').selectOption(mode);

    await preset.selectOption('indentation');
    await expect(page.locator('#spec')).toHaveValue(/indentation newline:/);
    await run.click();
    await expect(status).toContainText('13 tokens', { timeout: 30_000 });
    expect(JSON.parse(await tokens.textContent()).map(token => token.type)).toEqual(expect.arrayContaining(['INDENT', 'DEDENT']));

    await preset.selectOption('heredoc');
    await expect(page.locator('#spec')).toHaveValue(/scan_until_line/);
    await run.click();
    await expect(status).toContainText('3 tokens', { timeout: 30_000 });
    expect(JSON.parse(await tokens.textContent())).toEqual([['HEREDOC', 'hello\n'], ['HEREDOC', 'world\n'], ['WORD', 'next']]);

    await preset.selectOption('html-js');
    await expect(page.locator('#spec')).toHaveValue(/delegate PlaygroundJavaScriptLexer/);
    await run.click();
    await expect(status).toContainText('11 tokens', { timeout: 30_000 });
    expect(JSON.parse(await tokens.textContent())[3]).toMatchObject({
      type: 'JS_LET', value: 'let', location: { byte_begin: 23, line_begin: 3 },
    });
  });
}
