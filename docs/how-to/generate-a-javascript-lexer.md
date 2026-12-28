# Generate a JavaScript lexer

Generate an ECMAScript module from a portable specification and run it in
Node.js or a browser. The module has no dependencies and embeds its runtime.

## Check that the specification is portable

```sh
flexr check examples/toml/lexer.flexr --portable
```

The check prints nothing for the TOML example. Resolve each `FLEXR-E038`
blocker before generating. See the
[portable subset](../reference/cli.md#check-portability).

A value that needs Ruby is a blocker. The Ruby subset example builds a string
for each identifier:

```sh
flexr check examples/ruby_subset/lexer.flexr --portable
```

```text
error[FLEXR-E038]: token value expression cannot be reproduced outside Ruby
  --> examples/ruby_subset/lexer.flexr:7:1
  |
7 | {IDENT}           emit :IDENT, "#{text}:identifier"
  | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  help: emit text, a literal, or apply a supported String operation directly to text
```

## Generate the module

```sh
flexr generate examples/toml/lexer.flexr --target js -o lexer.mjs
```

Without `-o`, flexr writes `examples/toml/lexer.mjs`. Generation reads the
specification statically and reports the first `FLEXR-E038` blocker.
The `--standalone`,
`--target-ruby`, `--profile` and `--lrama-grammar` options apply
only to Ruby output.

## Scan input

```js
import { createLexer, TOKEN_TYPES } from "./lexer.mjs";

const lexer = createLexer('title = "flexr"');
for (const token of lexer) {
  console.log(token.type, token.start, token.end, token.value, lexer.utf16Range(token));
}
```

```text
NAME 0 5 title [ 0, 5 ]
EQUAL 6 7 = [ 6, 7 ]
STRING 8 15 "flexr" [ 8, 15 ]
```

`createLexer` accepts a string or a `Uint8Array` of UTF-8 bytes. A string is
encoded once with `TextEncoder`. Each token has these fields.

| Field | Meaning |
|---|---|
| `type` | Token kind as a string, or `null` for a rule without an action |
| `start`, `end` | UTF-8 byte offsets, matching Ruby `location.byte_begin` and `byte_end` |
| `value` | The matched text or the value from the rule's emit operation |
| `channel` | The emitted channel, or `"default"` |
| `leadingTrivia` | Channel tokens that precede this token |

The lexer also provides these methods and properties.

| Member | Meaning |
|---|---|
| `nextToken()` | Next token, or `null` at the end of input |
| `tokens()` | Remaining tokens as an array |
| `eachToken({ channels: "all" })` | Iterate all channels, including trivia |
| `text(token)` | Matched text decoded as UTF-8 |
| `utf16Range(token)`, `utf16Offset(byte)` | UTF-16 offsets for editors and `String#slice` |
| `lineColumn(byte)` | One-based `{ line, column }`, equal to the location in Ruby. The column counts characters |
| `beginState(name)`, `state` | Lexical state |
| `byteOffset` | Next byte to scan |

The module also exports `TOKEN_TYPES`, `STATES`, and `FlexrLexError`.
Integers outside JavaScript's safe integer range use `BigInt`. Ruby symbols
use `Symbol.for`. A byte slice that splits UTF-8 returns a `Uint8Array`.

## Use the module in TypeScript

Write the declarations next to the module with `--dts`. TypeScript finds
`lexer.d.mts` when you import `./lexer.mjs`.

```sh
flexr generate lexer.flexr --target js -o lexer.mjs --dts lexer.d.mts
```

A check of `token.type` also narrows `token.value`. For a rule with the action
`emit :FLOAT, text.to_f`, the value is a `number`:

```ts
import { createLexer, type Token } from "./lexer.mjs";

function show(token: Token): string {
  return token.type === "FLOAT" ? token.value.toFixed(2) : String(token.value);
}
```

The value of `text.to_i` has the type `number | bigint`.

The compiler reports a token type, state, or channel that the lexer does not
have. Add `--check` to the command in CI to find declarations that are out of
date.

## Handle errors

By default, an unmatched byte throws `FlexrLexError`. Its `code` is
`FLEXR-E000` and its `byteOffset` is the byte position. The lexer then resumes
after that byte, as Ruby does. Pass `errorMode` to choose another behavior.

```js
createLexer(input, { errorMode: "token" }); // emit { type: "error" } for each unmatched byte
createLexer(input, { errorMode: "panic" }); // skip unmatched bytes
```

Use `lineColumn` to tell the user where the error is:

```js
const lexer = createLexer(input);
try {
  lexer.tokens();
} catch (error) {
  if (!(error instanceof FlexrLexError)) throw error;
  const { line, column } = lexer.lineColumn(error.byteOffset);
  console.error(`${line}:${column}: ${error.message}`);
}
```

Set `maxTokenSize`, `maxLookaheadSize`, `maxStateStack`, or `maxSteps`
to bound scanning. Pass an `AbortSignal` as `signal` for cancellation.
A limit error exposes its diagnostic code and the current token's byte
offset.

## Verify against Ruby

```sh
flexr skeleton lexer.flexr --verify --targets ruby,js
```

The command runs each skeleton input through the generated Ruby lexer and the
JavaScript module with Node.js, in each error mode. It compares token kinds,
byte ranges, text, values, the final state, and the error position. It exits
with status 1 if any comparison differs. `--targets js` skips the comparison of
Ruby modes.

Run it on the TOML example:

```sh
flexr skeleton examples/toml/lexer.flexr --verify --targets ruby,js
```

The report ends with these lines:

```text
Parity: 434/434 cases matched in runtime, generated, standalone
Targets: 1302/1302 runs matched in ruby, js (error modes raise, token, panic)
```

For malformed UTF-8, the display text uses the replacement character and
`utf16Offset` counts each byte outside a valid sequence as one UTF-16 unit.
The original byte range remains available on the token.
