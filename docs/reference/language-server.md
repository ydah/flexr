# Language server

`flexr lsp` serves semantic highlighting and lexical diagnostics for documents
in one lexer language. The [Ruby LSP add-on](ruby-lsp.md) assists with editing
runtime lexer classes in Ruby.

## Start the server

Configure the editor's language client to launch one of these commands over
standard input and output.

```sh
flexr lsp --spec examples/json/lexer.flexr --token-map tokens.json
flexr lsp --generated lexer.rb --token-map tokens.json
```

For `--spec`, pass a `.flexr`, `.l`, or `.lex` rule file. For `--generated`,
use a non-standalone Ruby artifact. The file must define one UTF-8
`Flexr::Lexer` class. The server executes the selected lexer's Ruby code
and rule actions. Use a file you trust.

With `--spec`, Flexr loads a temporary Ruby file as in
[input tracing](cli.md#input-trace). If the code uses `require_relative`,
`__dir__`, or `__FILE__`, Flexr needs write access to the specification
directory. With `--generated`, the server loads the supplied Ruby file directly.

`tokens.json` maps emitted token names to standard LSP token types. The
optional `channels` object maps trivia channels and takes precedence over
a token name for a mapped channel.

```json
{
  "tokens": {
    "COLON": "operator",
    "STRING": "string",
    "NUMBER": "number",
    "TRUE": "keyword",
    "FALSE": "keyword",
    "NULL": "keyword"
  }
}
```

Select the same language in your editor client. For example, in a VS Code
extension using `vscode-languageclient`, select JSON documents and pass the
first command's arguments to a `TransportKind.stdio` language client.

## Protocol

The server supports incremental document changes, full semantic tokens and
deltas, range requests, and lexical diagnostics. It defaults to UTF-16
positions and supports negotiated UTF-8 and UTF-32 positions.

The server reuses the tokens outside an edit if the rules only emit, skip, or
change the lexical state, as `emit :NUMBER, text.to_i` and `push :string` do.
With `--spec`, it reads this from the actions. When other Ruby actions make
reuse unsafe, the server scans the document again after each edit. It reports
that mode, with the lines of these actions, on standard error. Pass
`--pure-actions` only if replaying the changed portion is sufficient for the
actions in your lexer. With `--generated`, all rules with an action block need
this option.

If an action raises an exception, for example `Integer(text)` for `09`, the
server writes the message to standard error. Semantic token requests for that
document then return an error until an edit corrects the text.
