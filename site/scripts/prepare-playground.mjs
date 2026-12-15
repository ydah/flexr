import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { cp, mkdir, mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { readStableFile, stableFiles } from './stable-release.mjs';

const site = fileURLToPath(new URL('..', import.meta.url));
const root = path.dirname(site);
const output = path.join(site, 'public/playground-runtime');
const useStable = process.env.FLEXR_PLAYGROUND_STABLE === '1';
const files = {};
const releaseLib = useStable ? stableFiles('lib') : [];
async function collect(directory) {
  for (const entry of await readdir(path.join(root, directory), { withFileTypes: true })) {
    const relative = path.posix.join(directory, entry.name);
    if (entry.isDirectory()) await collect(relative);
    else if (entry.name.endsWith('.rb')) files[`/app/${relative}`] = await readFile(path.join(root, relative), 'utf8');
  }
}
if (useStable) {
  for (const filename of releaseLib.filter(filename => filename.endsWith('.rb'))) {
    files[`/app/${filename}`] = readStableFile(filename);
  }
} else {
  await collect('lib');
}
const readSource = async filename => useStable ? readStableFile(filename) : readFile(path.join(root, filename), 'utf8');
// Each release's bridge, editable presets, and examples use the same specification format.
const extension = useStable
  ? stableFiles('examples/toml').find(file => file.startsWith('examples/toml/lexer.')).slice('examples/toml/lexer'.length)
  : '.flexr';
files['/app/playground.rb'] = await readSource('site/ruby/playground.rb');
await mkdir(path.join(site, '.astro'), { recursive: true });
await writeFile(path.join(site, '.astro/playground-presets.mjs'), await readSource('site/src/playground/presets.mjs'));
await mkdir(output, { recursive: true });
const inputs = {
  toml: 'title = "flexr"',
  graphql: 'query { user(id: 12) { name } }',
  sql: 'select name from users where id >= 12;',
};
const presets = {};
for (const [name, input] of Object.entries(inputs)) {
  const filename = `examples/${name}/lexer${extension}`;
  presets[name] = { source: await readSource(filename), input };
}
const updatedPresets = {
  absence: '/* 前 */first /* another comment */second',
  pattern: 'if ifx [[ababa end',
  keywords: 'if iffy else end',
  trivia: '# note\nalpha \tbeta',
  priority: 'if ifx',
  indentation: 'if ready:\n    run()\nfinish()',
  heredoc: '<<FIRST\nhello\nFIRST\n<<SECOND\nworld\nSECOND\nnext',
};
const releasedPresets = useStable ? stableFiles('site/ruby/presets') : null;
for (const [name, input] of Object.entries(updatedPresets)) {
  const filename = `site/ruby/presets/${name}${extension}`;
  if (releasedPresets && !releasedPresets.includes(filename)) continue;
  presets[name] = { source: await readSource(filename), input };
}
const htmlPreset = `site/ruby/presets/html_js${extension}`;
const javascriptLexer = 'site/ruby/presets/html_javascript.rb';
if (!releasedPresets || [htmlPreset, javascriptLexer].every(filename => releasedPresets.includes(filename))) {
  files['/app/lib/playground/html_javascript.rb'] = await readSource(javascriptLexer);
  presets['html-js'] = {
    source: await readSource(htmlPreset),
    input: '<p>Before</p>\n<script>\nlet x = 2;\n</script>\n<p>After</p>',
  };
}
const payload = JSON.stringify({ files });
await writeFile(path.join(output, 'flexr.json'), payload);
await writeFile(path.join(output, 'presets.json'), JSON.stringify(presets));

await rm(path.join(output, 'javascript'), { recursive: true, force: true });
await rm(path.join(output, 'javascript.json'), { force: true });
const cli = 'exe/flexr';
const hasTarget = useStable ? releaseLib.includes('lib/flexr/javascript.rb') : existsSync(path.join(root, cli));
if (hasTarget) {
  const javascriptExamples = {
    'json-example': ['json', '{"answer": 42, "ok": [true, null]}'],
    toml: ['toml', inputs.toml],
    graphql: ['graphql', inputs.graphql],
    sql: ['sql', inputs.sql],
  };
  const manifest = {};
  const releaseRoot = useStable ? await mkdtemp(path.join(tmpdir(), 'flexr-js-release-')) : null;
  const cwd = releaseRoot ?? root;
  try {
    if (releaseRoot) {
      for (const filename of [...releaseLib, cli]) {
        const destination = path.join(releaseRoot, filename);
        await mkdir(path.dirname(destination), { recursive: true });
        await writeFile(destination, files[`/app/${filename}`] ?? readStableFile(filename));
      }
    }
    await mkdir(path.join(output, 'javascript'), { recursive: true });
    for (const [name, [example, input]] of Object.entries(javascriptExamples)) {
      const spec = `examples/${example}/lexer${extension}`;
      const source = await readSource(spec);
      if (releaseRoot) {
        const destination = path.join(releaseRoot, spec);
        await mkdir(path.dirname(destination), { recursive: true });
        await writeFile(destination, source);
      }
      const module = `javascript/${example}.mjs`;
      execFileSync(process.env.FLEXR_RUBY || 'ruby', ['-Ilib', cli, 'generate', spec, '--target', 'js', '-o', path.join(output, module)],
        { cwd, stdio: ['ignore', 'pipe', 'inherit'] });
      const generated = await readFile(path.join(output, module), 'utf8');
      manifest[name] = { source, input, module, bytes: Buffer.byteLength(generated), header: generated.slice(0, generated.indexOf('\n\n')) };
    }
    await writeFile(path.join(output, 'javascript.json'), JSON.stringify(manifest));
    console.log(`Playground: generated ${Object.keys(manifest).length} JavaScript modules.`);
  } finally {
    if (releaseRoot) await rm(releaseRoot, { recursive: true, force: true });
  }
}
const wasm = path.join(site, 'node_modules/@ruby/4.0-wasm-wasi/dist');
await cp(path.join(wasm, 'ruby+stdlib.wasm'), path.join(output, 'ruby.wasm'));
await cp(path.join(wasm, 'LICENSE'), path.join(output, 'LICENSE'));
await cp(path.join(wasm, 'NOTICE'), path.join(output, 'NOTICE'));
console.log(`Playground: packaged ${Object.keys(files).length} Ruby files (${Buffer.byteLength(payload)} bytes).`);
