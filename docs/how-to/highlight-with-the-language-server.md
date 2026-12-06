# Highlight a language with the language server

`flexr lsp` turns a Flexr lexer into a language server that provides semantic
highlighting and lexical diagnostics. This guide serves TOML files with the
example TOML lexer, checks the server from a script, and then connects
Neovim.

## Map token kinds

Copy [`examples/toml/lexer.flexr.rb`](../../examples/toml/lexer.flexr.rb) to
`toml.flexr.rb`. Then map the token kinds you want highlighted to standard
LSP token types in `tokens.json`:

```json
{
  "tokens": {
    "NAME": "property",
    "STRING": "string",
    "NUMBER": "number",
    "BOOLEAN": "keyword",
    "EQUAL": "operator"
  }
}
```

Unmapped kinds are not highlighted. Create `config.toml` to highlight:

```toml
title = "flexr"
port = 8080
debug = true
```

## Check the server from a script

The server speaks JSON-RPC over standard input and output. This script opens
`config.toml`, requests semantic tokens, decodes them, and then sends an edit
that introduces an invalid byte. Save it as `smoke.rb`:

```ruby
require "json"
require "open3"

LEGEND = %w[namespace type class enum interface struct typeParameter parameter variable property enumMember event
            function method macro keyword modifier comment string number regexp operator decorator].freeze

Open3.popen3("flexr", "lsp", "--spec", "toml.flexr.rb", "--token-map", "tokens.json") do |stdin, stdout, stderr, _wait|
  stdin.binmode
  stdout.binmode
  send = lambda do |message|
    body = JSON.generate(message.merge(jsonrpc: "2.0"))
    stdin.write("Content-Length: #{body.bytesize}\r\n\r\n#{body}")
    stdin.flush
  end
  receive = lambda do
    length = stdout.gets("\r\n\r\n")[/Content-Length: (\d+)/, 1].to_i
    JSON.parse(stdout.read(length))
  end
  wait_for = ->(id) { loop { message = receive.call; return message if message["id"] == id } }

  uri = "file://#{File.expand_path("config.toml")}"
  text = File.read("config.toml")
  send.call(id: 1, method: "initialize", params: { capabilities: {} })
  puts "encoding: #{wait_for.call(1).dig("result", "capabilities", "positionEncoding")}"
  send.call(method: "initialized", params: {})
  send.call(method: "textDocument/didOpen",
            params: { textDocument: { uri: uri, languageId: "toml", version: 1, text: text } })
  send.call(id: 2, method: "textDocument/semanticTokens/full", params: { textDocument: { uri: uri } })
  data = wait_for.call(2).dig("result", "data")
  line = column = 0
  lines = text.lines
  data.each_slice(5) do |delta_line, delta_start, length, type, _modifiers|
    column = delta_line.zero? ? column + delta_start : delta_start
    line += delta_line
    puts "#{line}:#{column} #{lines[line][column, length].inspect} #{LEGEND[type]}"
  end
  send.call(method: "textDocument/didChange",
            params: { textDocument: { uri: uri, version: 2 },
                      contentChanges: [{ range: { start: { line: 1, character: 7 }, end: { line: 1, character: 11 } }, text: "80?" }] })
  diagnostics = receive.call
  puts "#{diagnostics["method"]}: #{diagnostics.dig("params", "diagnostics").map { |d| [d["range"]["start"], d["message"]] }.inspect}"
  send.call(id: 3, method: "shutdown")
  wait_for.call(3)
  send.call(method: "exit")
  stdin.close
  warn stderr.read
end
```

```sh
ruby smoke.rb
```

```text
encoding: utf-16
0:0 "title" property
0:6 "=" operator
0:8 "\"flexr\"" string
1:0 "port" property
1:5 "=" operator
1:7 "8080" number
2:0 "debug" property
2:6 "=" operator
2:8 "true" keyword
textDocument/publishDiagnostics: [[{"line" => 1, "character" => 9}, "unexpected byte \"?\""]]
```

Positions are zero-based lines and UTF-16 columns unless the client
negotiates UTF-8 or UTF-32. The edit replaces `8080` with `80?`, and the
server reports the unmatched `?` as a diagnostic.

## Connect Neovim

Neovim 0.11 or later can start the server for TOML buffers. Add this to
`init.lua`, and open Neovim in the directory that contains `tokens.json`:

```lua
vim.lsp.config("flexr_toml", {
  cmd = { "flexr", "lsp", "--spec", "toml.flexr.rb", "--token-map", "tokens.json" },
  filetypes = { "toml" },
  root_markers = { "tokens.json" },
})
vim.lsp.enable("flexr_toml")
```

Open `config.toml`, place the cursor on `8080`, and run `:Inspect`. The
semantic token section lists `@lsp.type.number.toml`. To check this without
the editor UI, save the following as `check.lua`:

```lua
vim.wait(10000, function()
  return #vim.inspect_pos(0, 1, 7).semantic_tokens > 0
end)
for _, pos in ipairs({ { 0, 0 }, { 0, 8 }, { 1, 7 }, { 2, 8 } }) do
  local tokens = vim.inspect_pos(0, pos[1], pos[2]).semantic_tokens
  print(string.format("%d:%d %s", pos[1], pos[2], tokens[1] and tokens[1].opts.hl_group or "none"))
end
vim.cmd("qa!")
```

```sh
nvim --headless config.toml -c "luafile check.lua"
```

```text
0:0 @lsp.type.property.toml
0:8 @lsp.type.string.toml
1:7 @lsp.type.number.toml
2:8 @lsp.type.keyword.toml
```

Other editors need the same command and arguments in a client that uses
standard input and output. The server executes the lexer file and its rule
actions, so serve only lexers you trust. See the
[language server reference](../reference/language-server.md) for
`--generated`, channel mappings, and incremental updates.
