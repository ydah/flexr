// Tokenizes lines with vscode-textmate and vscode-oniguruma.
// Usage: node textmate.cjs ENGINE_DIR < {"grammar": {...}, "lines": ["..."]}
// ENGINE_DIR contains vscode-textmate/ and vscode-oniguruma/ package directories.
"use strict";

const fs = require("fs");
const path = require("path");

const engineDir = process.argv[2];
const onig = require(path.join(engineDir, "vscode-oniguruma", "release", "main.js"));
const textmate = require(path.join(engineDir, "vscode-textmate", "release", "main.js"));
const input = JSON.parse(fs.readFileSync(0, "utf8"));

(async () => {
  const wasm = fs.readFileSync(path.join(engineDir, "vscode-oniguruma", "release", "onig.wasm"));
  await onig.loadWASM(wasm.buffer.slice(wasm.byteOffset, wasm.byteOffset + wasm.byteLength));
  const registry = new textmate.Registry({
    onigLib: Promise.resolve({
      createOnigScanner: (patterns) => new onig.OnigScanner(patterns),
      createOnigString: (string) => new onig.OnigString(string),
    }),
    loadGrammar: async () => input.grammar,
  });
  const grammar = await registry.loadGrammar(input.grammar.scopeName);
  let stack = textmate.INITIAL;
  const lines = input.lines.map((line) => {
    const result = grammar.tokenizeLine(line, stack);
    stack = result.ruleStack;
    return result.tokens.map((token) => {
      const scope = token.scopes.length > 1 ? token.scopes[token.scopes.length - 1] : null;
      return [token.startIndex, token.endIndex, scope];
    });
  });
  process.stdout.write(JSON.stringify(lines));
})().catch((error) => {
  process.stderr.write(`${error.stack}\n`);
  process.exit(1);
});
