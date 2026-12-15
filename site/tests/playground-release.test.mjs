import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { cp, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { devNull, tmpdir } from 'node:os';
import path from 'node:path';

test('packages docs, lexer and presets from the selected release', async () => {
  const repo = await mkdtemp(path.join(tmpdir(), 'flexr-playground-release-'));
  const site = path.join(repo, 'site');
  const git = (...args) => execFileSync('git', args, {
    cwd: repo,
    env: { ...process.env, GIT_CONFIG_GLOBAL: devNull, GIT_CONFIG_NOSYSTEM: '1' }
  });
  const write = async (name, contents) => {
    const filename = path.join(repo, name);
    await mkdir(path.dirname(filename), { recursive: true });
    await writeFile(filename, contents);
  };
  const readAsset = async name => JSON.parse(await readFile(path.join(site, 'public/playground-runtime', name), 'utf8'));
  const prepare = (script, env = {}) => {
    const cleanEnv = { ...process.env };
    delete cleanEnv.FLEXR_STABLE_RELEASE_TAG;
    delete cleanEnv.FLEXR_PLAYGROUND_STABLE;
    execFileSync(process.execPath, [`scripts/prepare-${script}.mjs`], {
      cwd: site, env: { ...cleanEnv, ...env }, stdio: 'pipe'
    });
  };
  const docs = 'site/src/content/docs/getting-started.md';
  const stableDocs = 'site/src/content/docs/stable/getting-started.md';
  const fixedDocLink = 'https://github.com/ydah/flexr/blob/main/lib/flexr.rb';

  try {
    git('init', '-q');
    await write('lib/flexr/version.rb', 'Flexr::VERSION = "2.0.0"\n');
    await write('lib/flexr.rb', '# Released lexer\n');
    await write('site/ruby/playground.rb', '# Released bridge\n');
    await write('site/src/playground/presets.mjs', '# Released builtins\n');
    for (const name of ['toml', 'graphql', 'sql']) {
      await write(`examples/${name}/lexer.flexr`, `# Released ${name}\n`);
    }
    await write('site/ruby/presets/heredoc.flexr', '# Released heredoc preset\n');
    await write('site/ruby/presets/html_js.flexr', '# Released HTML and JS preset\n');
    await write(docs, `Default release docs. [Lexer](${fixedDocLink})\n`);
    git('add', 'lib', 'examples', 'site/ruby', 'site/src/playground', docs);
    git('-c', 'user.name=flexr test', '-c', 'user.email=flexr@example.invalid', '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Release');
    git('tag', 'v2.0.0');
    await write('lib/flexr.rb', '# Main lexer\n');
    await write('lib/main-only.rb', '# Next release\n');
    await write('examples/toml/lexer.flexr', '# Main TOML\n');
    await write('site/ruby/playground.rb', '# Playground bridge\n');
    await write('site/src/playground/presets.mjs', '# Builtins\n');
    await write('site/ruby/presets/absence.flexr', '# Main absence preset\n');
    await write('site/ruby/presets/pattern.flexr', '# Main pattern preset\n');
    await write('site/ruby/presets/keywords.flexr', '# Main keyword preset\n');
    await write('site/ruby/presets/trivia.flexr', '# Main trivia preset\n');
    await write('site/ruby/presets/priority.flexr', '# Main priority preset\n');
    await write('site/ruby/presets/indentation.flexr', '# Main indentation preset\n');
    await write('site/ruby/presets/heredoc.flexr', '# Main heredoc preset\n');
    await write('site/ruby/presets/html_js.flexr', '# Main HTML and JS preset\n');
    await write('site/ruby/presets/html_javascript.rb', '# Main JavaScript lexer\n');
    await cp(new URL('../scripts/', import.meta.url), path.join(site, 'scripts'), { recursive: true });
    for (const asset of ['ruby+stdlib.wasm', 'LICENSE', 'NOTICE']) {
      await write(`site/node_modules/@ruby/4.0-wasm-wasi/dist/${asset}`, '');
    }

    const javascriptManifest = path.join(site, 'public/playground-runtime/javascript.json');
    await write('site/public/playground-runtime/javascript.json', '{"stale": {}}');
    prepare('playground');
    // Without exe/flexr there is no JavaScript target, so stale JavaScript mode assets are removed.
    assert.equal(existsSync(javascriptManifest), false);
    assert.equal((await readAsset('flexr.json')).files['/app/lib/flexr.rb'], '# Main lexer\n');
    assert.equal((await readAsset('presets.json')).toml.source, '# Main TOML\n');
    assert.equal((await readAsset('presets.json')).absence.source, '# Main absence preset\n');
    assert.equal((await readAsset('presets.json')).keywords.source, '# Main keyword preset\n');
    assert.equal((await readAsset('presets.json')).trivia.source, '# Main trivia preset\n');
    assert.equal((await readAsset('presets.json')).priority.source, '# Main priority preset\n');
    assert.equal((await readAsset('presets.json')).indentation.source, '# Main indentation preset\n');
    assert.equal((await readAsset('presets.json')).heredoc.source, '# Main heredoc preset\n');
    assert.equal((await readAsset('presets.json'))['html-js'].source, '# Main HTML and JS preset\n');
    const helper = '/app/lib/playground/html_javascript.rb';
    assert.equal((await readAsset('flexr.json')).files[helper], '# Main JavaScript lexer\n');
    prepare('docs');
    assert.equal(await readFile(path.join(repo, stableDocs), 'utf8'),
      'Default release docs. [Lexer](https://github.com/ydah/flexr/blob/v2.0.0/lib/flexr.rb)\n');
    await write('exe/flexr', '#!/usr/bin/env ruby\nabort "the stable Playground must not run the checkout generator"\n');
    prepare('playground', { FLEXR_PLAYGROUND_STABLE: '1' });
    assert.equal(existsSync(javascriptManifest), false);
    const { files } = await readAsset('flexr.json');
    assert.equal(files['/app/lib/flexr.rb'], '# Released lexer\n');
    assert.equal(files['/app/lib/main-only.rb'], undefined);
    assert.equal(files['/app/playground.rb'], '# Released bridge\n');
    assert.equal(await readFile(path.join(site, '.astro/playground-presets.mjs'), 'utf8'), '# Released builtins\n');
    assert.equal((await readAsset('presets.json')).toml.source, '# Released toml\n');
    assert.equal((await readAsset('presets.json')).absence, undefined);
    assert.equal((await readAsset('presets.json')).pattern, undefined);
    assert.equal((await readAsset('presets.json')).keywords, undefined);
    assert.equal((await readAsset('presets.json')).trivia, undefined);
    assert.equal((await readAsset('presets.json')).priority, undefined);
    assert.equal((await readAsset('presets.json')).indentation, undefined);
    assert.equal((await readAsset('presets.json')).heredoc.source, '# Released heredoc preset\n');
    assert.equal((await readAsset('presets.json'))['html-js'], undefined);
    assert.equal(files[helper], undefined);

    await write(docs, `Selected release docs. [Lexer](${fixedDocLink})\n`);
    await write('lib/flexr.rb', '# Selected release lexer\n');
    await write('lib/flexr/version.rb', 'Flexr::VERSION = "2.99.0"\n');
    await write('site/ruby/presets/html_javascript.rb', '# Released JavaScript lexer\n');
    await write('lib/flexr/javascript.rb', '# Released generator\n');
    await write('lib/flexr/javascript/runtime.js', '// Released JS runtime\n');
    await write('examples/json/lexer.flexr', '# Released json\n');
    await write('exe/flexr', `
abort "wrong source tree" unless File.read("lib/flexr/javascript/runtime.js") == "// Released JS runtime\\n"
File.write(ARGV.last, "// Generated by the tagged generator\\n\\n// #{File.read(ARGV[1]).strip}\\n")
`);
    git('add', docs, 'lib/flexr.rb', 'lib/flexr', 'examples/json', 'exe/flexr', 'site/ruby/presets/html_javascript.rb');
    git('-c', 'user.name=flexr test', '-c', 'user.email=flexr@example.invalid', '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Ship the JavaScript helper');
    git('tag', 'v2.99.0');
    await write(docs, 'Development docs.\n');
    await write('exe/flexr', 'abort "the stable Playground must use the tagged generator"\n');
    await write('lib/flexr/javascript/runtime.js', '// Main JS runtime\n');
    await write('site/ruby/presets/html_javascript.rb', '# Main JavaScript lexer\n');

    const selected = { FLEXR_STABLE_RELEASE_TAG: 'v2.99.0' };
    prepare('docs', selected);
    assert.equal(await readFile(path.join(repo, stableDocs), 'utf8'),
      'Selected release docs. [Lexer](https://github.com/ydah/flexr/blob/v2.99.0/lib/flexr.rb)\n');
    prepare('playground', { ...selected, FLEXR_PLAYGROUND_STABLE: '1' });
    const selectedFiles = (await readAsset('flexr.json')).files;
    assert.equal(selectedFiles['/app/lib/flexr.rb'], '# Selected release lexer\n');
    assert.equal(selectedFiles['/app/lib/flexr/version.rb'], 'Flexr::VERSION = "2.99.0"\n');
    assert.equal(selectedFiles['/app/lib/main-only.rb'], undefined);
    assert.equal((await readAsset('presets.json')).toml.source, '# Released toml\n');
    assert.equal((await readAsset('presets.json'))['html-js'].source, '# Released HTML and JS preset\n');
    assert.equal(selectedFiles[helper], '# Released JavaScript lexer\n');
    const javascript = await readAsset('javascript.json');
    assert.equal(javascript.toml.source, '# Released toml\n');
    assert.equal(javascript['json-example'].source, '# Released json\n');
    assert.equal(javascript.toml.header, '// Generated by the tagged generator');
    assert.equal(await readFile(path.join(site, 'public/playground-runtime', javascript.toml.module), 'utf8'),
      '// Generated by the tagged generator\n\n// # Released toml\n');

    assert.throws(() => prepare('docs', { FLEXR_STABLE_RELEASE_TAG: 'v2.98.0' }), /refs\/tags\/v2\.98\.0/);
    assert.throws(() => prepare('docs', { FLEXR_STABLE_RELEASE_TAG: 'v2.99.0-rc.1' }), /FLEXR_STABLE_RELEASE_TAG/);
  } finally {
    await rm(repo, { recursive: true, force: true });
  }
});
