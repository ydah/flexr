# Language server

`flexr lsp` serves semantic highlighting and lexical diagnostics for documents
in one lexer language. The [Ruby LSP addon](ruby-lsp.md) assists with editing
the Ruby lexer specifications themselves.

## Start the server

Configure the editor's language client to launch one of these commands over
standard input and output.

```sh
flexr lsp --spec examples/toml/lexer.flexr.rb --token-map tokens.json
flexr lsp --generated lexer.rb --token-map tokens.json
```

The file must define one UTF-8 `Flexr::Lexer` class. For `--generated`, use a
non-standalone Ruby artifact. The server executes the selected Ruby file and
its rule actions. Use a file you trust.

`tokens.json` maps emitted token names to standard LSP token types. The
optional `channels` object maps trivia channels and takes precedence over
a token name for a mapped channel.

```json
{
  "tokens": {
    "NAME": "variable",
    "EQUAL": "operator",
    "STRING": "string",
    "NUMBER": "number",
    "BOOLEAN": "keyword"
  }
}
```

Select the same language in your editor client. For example, in a VS Code
extension using `vscode-languageclient`, select TOML documents and pass the
first command's arguments to a `TransportKind.stdio` language client.

## Protocol

The server supports incremental document changes, full semantic tokens and
deltas, range requests, and lexical diagnostics. It defaults to UTF-16
positions and supports negotiated UTF-8 and UTF-32 positions.

Declarative emit and skip rules can reuse tokens across edits. When arbitrary
Ruby actions make reuse unsafe, the server scans the document again and
reports that mode on standard error. Pass `--pure-actions` only if replaying
the changed portion is sufficient for the actions in your lexer.
