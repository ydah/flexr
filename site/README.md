# flexr product site

This directory contains the Astro and RDoc site for flexr. The Playground
runs real Ruby and flexr locally through a pinned ruby.wasm runtime.

## Documentation index and reference manual

RDoc renders `doc/Index.md` and `doc/development/` at the site root. Edit
`doc/manual/manual.md` for the single-page manual at `/flexr/manual.html`.
Keep one title and use second- and third-level headings for chapters and sections.
The build numbers them, creates anchor links, and reads the version from Flexr.
Run `pnpm prepare:docs` in this directory to rebuild the pages after editing.

The documentation index is the only home page. The former `/flexr/overview/`
redirects to it. The manual, Ruby API, versioned guides and Playground share
RDoc's Aliki theme and navigation. Edit `src/content/docs/development.md` to
update the maintainer index at `/flexr/development/`. Astro publishes the
repository's `docs/` Markdown and `CONTRIBUTING.md` directly. Keep links in
those documents relative to the source so they work on GitHub too.

## Documentation versions

The existing documentation URLs describe `main`. The version links on each
page switch to the same topic under `/flexr/stable/` when that topic exists in
the release. If a topic is available in only one version, the link opens
Getting started in the other version.

`pnpm dev` and `pnpm build` copy the release's Markdown from Git into the
ignored `src/content/docs/stable/` directory. The GitHub Pages build selects
the latest published stable GitHub release. Its tag supplies both the
documentation and the public Playground's Ruby library and example presets.
After publishing the gem and GitHub Release, the release workflow refreshes
Pages when GitHub lists that tag as its latest stable release.

Local builds default to `v2.0.0`. To reproduce a Pages build for a specific
release, fetch its tag if needed and pass it to the build:

```sh
FLEXR_STABLE_RELEASE_TAG=v2.0.0 FLEXR_PLAYGROUND_STABLE=1 pnpm build
```

## Local development

```sh
cd site
bundle install
pnpm install
pnpm dev
```

Run the same checks used by the Pages workflow:

```sh
pnpm verify
pnpm test
pnpm build
pnpm exec playwright install chromium
pnpm test:browser
```

`pnpm dev`, `pnpm build`, and `pnpm test` package the current repository's Ruby
files and copy the pinned runtime into ignored `public/playground-runtime` assets.
The WASM binary and source bundle are not checked into Git. The deployment build
produces them, including the Ruby distribution's license and notice.

The first Run lazily creates a worker and downloads the runtime. Every run starts
a new Ruby VM, loads the specification, compiles with flexr, executes its actions,
and returns tokens, real diagnostics, DOT, trace steps, and generated Ruby.
When the worker loads flexr, the version label shows the value that the gemspec
uses for the bundled source.
The playground treats source as a `.flexr` rule file. Tests cover both runtime
and generated execution. The same rule syntax applies to `flexr check` and
the generator. Specifications must be self-contained
or use the bundled Ruby libraries. Additional gems and local companion files
are unavailable.
The [ruby.wasm WASI limitations](https://ruby.github.io/ruby.wasm/README_md.html),
including unsupported thread creation, also apply.

## JavaScript mode

`pnpm dev`, `pnpm build`, and `pnpm test` run `flexr generate --target js` for
JSON, TOML, GraphQL, and SQL. Use Ruby 3.4 or later on `PATH`, or set
`FLEXR_RUBY` to the Ruby executable. The build writes the modules and a manifest
to `public/playground-runtime/`. When `FLEXR_PLAYGROUND_STABLE=1`, the selected
release tag supplies the generator and examples. Tags that predate the target
omit JavaScript mode.

JavaScript mode loads the manifest and the selected module to scan input. The
module runs on the page and displays token values, byte offsets, and UTF-16
ranges. Use Runtime or Generated mode for edited specifications, match
decisions, and DFA diagrams.

The original three presets remain editable starting points. TOML, GraphQL, and
SQL subset presets load the actual repository example sources, packaged at build
time, so their lexer rules are maintained in one place.

The context presets show `INDENT` and `DEDENT` locations, heredoc bodies delimited
by the tag in each opener, and JavaScript tokens with locations in the enclosing
HTML. The HTML preset loads a small JavaScript lexer bundled in the WASM library
files. To use the generated HTML lexer locally, place the child lexer at
`playground/html_javascript.rb` on Ruby's load path. A public build offers this
preset when both the HTML rule file and the JavaScript lexer are in the pinned release.
[JavaScript lexer source](ruby/presets/html_javascript.rb)

The main page stops execution after five seconds; runtime download/startup has a
30-second limit. Source and input are limited to 20,000 characters each, DFA
construction to 1024 states, and output to 4 MB. Graphviz loads in a separate
worker only when Draw DFA is selected and has its own five-second limit.

Source/input are not uploaded by the application. Share links store them in the
URL fragment, and opening a link never executes it. Review shared Ruby before
running it. Workers isolate the UI and have a virtual filesystem; they are not a
complete hostile-code or memory sandbox. The page applies a CSP, disables common
network APIs in the Ruby worker after loading assets, and sanitizes rendered SVG.
Ruby actions can still modify their VM and interact with worker JavaScript.

## Size and startup measurements

Measured on 2026-11-21, macOS arm64, Headless Chrome 157, using the local static
preview server without network throttling:

| Asset | Uncompressed bytes | gzip bytes |
|---|---:|---:|
| Ruby 4.0.0 and standard library | 32,555,374 | 10,114,484 |
| flexr Ruby files and bridge | 533,463 | 119,954 |
| TOML, GraphQL, and SQL presets | 2,750 | 838 |

One browser run measured 43 ms for downloading/compiling the runtime and 203 ms
for starting the VM and loading flexr. These local numbers do not predict a
remote cold download. The UI reports measured sizes and timings on every run.
Initial page loading fetches neither Ruby WASM nor Graphviz; the browser test
checks that no WASM request occurs before Run or when opening a share link.

For local Chrome instead of a Playwright download, set
`PLAYWRIGHT_CHROMIUM_EXECUTABLE` to its executable path. Screenshots from the
browser tests are written to ignored `test-results/` directories.
