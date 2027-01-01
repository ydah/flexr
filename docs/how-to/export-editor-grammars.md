# Export editor grammars

Export a Flexr specification as a TextMate grammar for editors such as VS Code,
or as a Monarch tokenizer for the Monaco editor. The exporter checks that the
editor engine selects the same rules and match lengths as Flexr. If selection differs, it stops
with a witness input.

## Export a TextMate grammar

Copy [`examples/graphql/lexer.flexr`](../../examples/graphql/lexer.flexr)
to `graphql.flexr`. Map token kinds to TextMate scopes in `scopes.json`:

```json
{
  "tokens": {
    "NAME": "variable.other.graphql",
    "STRING": "string.quoted.double.graphql",
    "NUMBER": "constant.numeric.graphql",
    "DOLLAR": "punctuation.definition.variable.graphql",
    "AT": "punctuation.definition.directive.graphql"
  }
}
```

```sh
flexr export graphql.flexr --to textmate --token-map scopes.json -o graphql.tmLanguage.json
```

The command exits with status 0. The grammar's `scopeName` is
`source.graphql_example.lexer`, derived from the class path
`GraphqlExample::Lexer`. Unmapped kinds and skipped text get no token scope.

## Tokenize with the VS Code engine

VS Code tokenizes TextMate grammars with `vscode-textmate` and
`vscode-oniguruma`. Install them in the same directory:

```sh
npm install vscode-textmate@9.3.2 vscode-oniguruma@1.7.0
```

Save this script as `tokenize.cjs`:

```js
const fs = require("fs");
const oniguruma = require("vscode-oniguruma");
const textmate = require("vscode-textmate");

const [grammarPath, inputPath] = process.argv.slice(2);
const grammarJson = JSON.parse(fs.readFileSync(grammarPath, "utf8"));

(async () => {
  const wasm = fs.readFileSync(require.resolve("vscode-oniguruma/release/onig.wasm"));
  await oniguruma.loadWASM(wasm.buffer.slice(wasm.byteOffset, wasm.byteOffset + wasm.byteLength));
  const registry = new textmate.Registry({
    onigLib: Promise.resolve({
      createOnigScanner: (patterns) => new oniguruma.OnigScanner(patterns),
      createOnigString: (text) => new oniguruma.OnigString(text),
    }),
    loadGrammar: async () => grammarJson,
  });
  const grammar = await registry.loadGrammar(grammarJson.scopeName);
  let stack = textmate.INITIAL;
  fs.readFileSync(inputPath, "utf8").split("\n").forEach((line, row) => {
    const result = grammar.tokenizeLine(line, stack);
    stack = result.ruleStack;
    for (const token of result.tokens) {
      if (token.scopes.length > 1) {
        console.log(`${row}:${token.startIndex} ${line.slice(token.startIndex, token.endIndex)} ${token.scopes.at(-1)}`);
      }
    }
  });
})();
```

Create `query.graphql`:

```graphql
query ($id: ID!) {
  user(id: $id, name: "Ada") @cached { name }
}
```

```sh
node tokenize.cjs graphql.tmLanguage.json query.graphql
```

```text
0:0 query variable.other.graphql
0:7 $ punctuation.definition.variable.graphql
0:8 id variable.other.graphql
0:12 ID variable.other.graphql
1:2 user variable.other.graphql
1:7 id variable.other.graphql
1:11 $ punctuation.definition.variable.graphql
1:12 id variable.other.graphql
1:16 name variable.other.graphql
1:22 "Ada" string.quoted.double.graphql
1:29 @ punctuation.definition.directive.graphql
1:30 cached variable.other.graphql
1:39 name variable.other.graphql
```

Flexr selects the same text ranges for these mapped kinds. To use the grammar in
VS Code, add it to an extension's `contributes.grammars` with its
`scopeName`.

## Export a Monarch tokenizer

Monarch token names are free-form strings. Map them in
`monarch-tokens.json`:

```json
{
  "tokens": {
    "NAME": "identifier",
    "STRING": "string",
    "NUMBER": "number",
    "DOLLAR": "variable",
    "AT": "annotation"
  }
}
```

```sh
flexr export graphql.flexr --to monarch --token-map monarch-tokens.json -o graphql.monarch.json
```

The JSON sets `"unicode": true`, `"includeLF": true`, and `"start": "root"`.
Before writing it, the exporter runs every exported regexp in Node.js and in
Onigmo on inputs generated from the rules. Node.js must be on `PATH`, or set
`FLEXR_NODE` to its executable. In the page that hosts Monaco, register a
language and pass the parsed JSON object as its tokenizer:

```js
monaco.languages.register({ id: "graphql" });
monaco.languages.setMonarchTokensProvider("graphql", tokenizer);
```

Here `tokenizer` is the parsed contents of `graphql.monarch.json`. Monaco then
assigns `identifier`, `string`, `number`, `variable`, and `annotation` to the
same text ranges as the TextMate scopes above.

## When the export stops

Editors try a state's patterns in order and take the first one that matches.
Flexr takes the longest match, so the exporter changes the order where it
matters:

- It writes a longer rule first. Your file can have `[0-9]+` before
  `[0-9]+\.[0-9]+`.
- It writes the longest choice of a regexp first, as in `<=|<` for `<|<=`.
- An earlier rule that wins ties stays first, and the exporter forbids the
  characters that continue it. It writes `if` before a name rule as
  `(?:if)(?![0-9A-Z_a-z])`, so an editor reads `iffy` as one name. Where one
  character does not tell, it forbids up to four: `[0-9]+` before
  `[0-9]+(\.[0-9]+)?` becomes `(?:[0-9]+)(?![0-9]|\.[0-9])`.
- It writes the choices of a rule as separate patterns if they need different
  lookaheads, or if only some of them can continue on the next line.

The exporter reports an input where the choices still differ. Save this
specification as `dates.flexr` and export it:

```lex
%%
[0-9]+  emit :INTEGER
[0-9]+(-[0-9]{2}-[0-9]{2})?  emit :DATE
[ \n]+  skip
%%
class DatesLexer < Flexr::Lexer
end
```

```sh
flexr export dates.flexr --to textmate -o dates.tmLanguage.json
```

```text
error[FLEXR-E036]: TextMate rule selection differs in state :initial for "0-00-00" at byte 0
  --> dates.flexr:3:1
  |
3 | [0-9]+(-[0-9]{2}-[0-9]{2})?  emit :DATE
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

Both rules match `0`, so `INTEGER` must stay first, but an editor would then
stop after `0` in `0-00-00`, because the rest is longer than four characters.
The command exits with status 1 and writes no file. To export this
specification, write the second rule so that it does not match integers, as in
`[0-9]+-[0-9]{2}-[0-9]{2}`.

A language with `/* */` comments and a `/` operator stops the export too. An editor
starts a comment at `/*`, but without a closing `*/` Flexr reads the operator. Add
`--allow-unclosed` to accept that an editor colors an unclosed comment to the end
of the file. The Rouge export does not need the option.

A rule can depend on the text after it on the same line, as in `(if|else)\b` or
`[a-z]+(?=\()`. The exporter stops for rules that need context an editor does not
track, such as the previous token or a later line, and for most rules that can
match across a line feed. See
[Export an editor grammar](../reference/cli.md#export-an-editor-grammar)
for the complete rules.
