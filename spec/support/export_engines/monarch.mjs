// Tokenizes lines with Monaco's Monarch tokenizer.
// Usage: node monarch.mjs MONARCH_DIR < {"grammar": {...}, "lines": ["..."], "eols": [true]}
// MONARCH_DIR is monaco-editor/esm/vs/editor/standalone/common/monarch.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const monarchDir = process.argv[2];
const { compile } = await import(pathToFileURL(join(monarchDir, "monarchCompile.js")));
const { MonarchTokenizer } = await import(pathToFileURL(join(monarchDir, "monarchLexer.js")));
const input = JSON.parse(readFileSync(0, "utf8"));
const languageId = "flexr";
const lexer = compile(languageId, input.grammar);
const configuration = { getValue: () => 1 << 30, onDidChangeConfiguration: () => ({ dispose() {} }) };
const tokenizer = new MonarchTokenizer({}, {}, languageId, lexer, configuration);
const suffix = `.${languageId}`;

let state = tokenizer.getInitialState();
const lines = input.lines.map((line, index) => {
  const eol = input.eols[index];
  const result = tokenizer.tokenize(line, eol, state);
  state = result.endState;
  const length = line.length + (eol && input.grammar.includeLF ? 1 : 0);
  return result.tokens.map((token, position) => {
    const next = result.tokens[position + 1];
    const type = token.type.endsWith(suffix) ? token.type.slice(0, -suffix.length) : token.type;
    return [token.offset, next ? next.offset : length, type === "" ? null : type];
  });
});
process.stdout.write(JSON.stringify(lines));
