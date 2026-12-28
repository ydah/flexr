# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"
require_relative "../lib/flexr/lsp"
require_relative "../lib/flexr/lsp/transport"
require_relative "../lib/flexr/text_positions"

RSpec.describe "flexr lsp" do
  def send_message(out, method, params = {}, id: nil)
    message = {jsonrpc: "2.0", method: method, params: params}
    message[:id] = id unless id.nil?
    body = JSON.generate(message)
    out.write("Content-Length: #{body.bytesize}\r\n\r\n#{body}")
    out.flush
  end

  def receive(input)
    header = input.gets("\r\n\r\n")
    raise "server closed its output" unless header

    length = header[/Content-Length: (\d+)/i, 1].to_i
    JSON.parse(input.read(length))
  end

  def result(input, id)
    loop do
      message = receive(input)
      next unless message["id"] == id

      return message.fetch("result")
    end
  end

  def session(rules, tokens, text, encoding: "utf-16", edits: [])
    Dir.mktmpdir do |directory|
      spec = File.join(directory, "lexer.flexr")
      map = File.join(directory, "tokens.json")
      File.write(spec, "%x tag\n%%\n#{rules}\n%%\nclass SessionLexer < Flexr::Lexer\nend\n")
      File.write(map, JSON.generate(tokens: tokens, channels: {}))
      document = {uri: "file:///a.txt"}
      input = StringIO.new("".b)
      send_message(input, "initialize", {capabilities: {general: {positionEncodings: [encoding]}}}, id: 1)
      send_message(input, "textDocument/didOpen", {textDocument: document.merge(version: 1, text: text)})
      edits.each.with_index(2) do |(line, first, last, replacement), version|
        range = {start: {line: line, character: first}, end: {line: line, character: last}}
        send_message(input, "textDocument/didChange", {textDocument: document.merge(version: version), contentChanges: [{range: range, text: replacement}]})
      end
      send_message(input, "textDocument/semanticTokens/full", {textDocument: document}, id: 2)
      send_message(input, "shutdown", id: 3)
      send_message(input, "exit")
      input.rewind
      output = StringIO.new("".b)
      errors = StringIO.new
      status = Flexr::LSP.command(["--spec", spec, "--token-map", map], input: input, out: output, err: errors)
      output.rewind
      messages = []
      messages << receive(output) until output.eof?
      [status, messages, errors.string]
    end
  end

  it "reports characters that no rule matches once, in every position encoding" do
    {"utf-8" => [[3, 5], [5, 9]], "utf-16" => [[3, 4], [4, 6]], "utf-32" => [[3, 4], [4, 5]]}.each do |encoding, columns|
      status, messages, errors = session("[a-z]+  emit :W\n\\s+  skip", {"W" => "variable", "error" => "string"}, "ab é😀 c", encoding: encoding)
      diagnostics = messages.find { |message| message["method"] == "textDocument/publishDiagnostics" }.dig("params", "diagnostics")

      expect([status, errors]).to eq([0, ""])
      expect(diagnostics.map { |item| item["message"] }).to eq(["unexpected input \"é\"", "unexpected input \"😀\""])
      expect(diagnostics.map { |item| item["range"].values_at("start", "end").map { |position| position["character"] } }).to eq(columns)
      data = messages.find { |message| message["id"] == 2 }.dig("result", "data")
      column = 0
      tokens = data.each_slice(5).map { |_, delta, length| [column += delta, column + length] }
      last = columns.last.last + 1
      expect(tokens).to eq([[0, 2], *columns, [last, last + 1]])
    end
  end

  it "moves the errors after an edit and keeps the errors before it" do
    edits = [[1, 1, 1, "\n! c"], [2, 0, 1, ""], [0, 0, 1, "a"]]
    _status, messages, = session("[a-z]+  emit :W\n\\s+  skip", {"W" => "variable"}, "!\nb\né d !", edits: edits)
    positions = messages.select { |message| message["method"] == "textDocument/publishDiagnostics" }.map do |message|
      message.dig("params", "diagnostics").map { |item| item.dig("range", "start").values_at("line", "character") }
    end

    expect(positions).to eq([
      [[0, 0], [2, 0], [2, 4]],
      [[0, 0], [2, 0], [3, 0], [3, 4]],
      [[0, 0], [3, 0], [3, 4]],
      [[3, 0], [3, 4]]
    ])
  end

  it "reads the first error in the state where it occurs" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :W)
      rule(/</) { push_state :tag }
      state(:tag) { rule(/[0-9]+\.[0-9]+/, emit: :N) }
    end
    snapshot = Flexr::Runtime::PositionedIncremental.new(lexer, "é<1.5", error_mode: :token, pure_actions: true)
    snapshot = snapshot.relex(Flexr::Runtime::Edit.new(start_byte: 0, end_byte: 2, replacement: "ab"))
    snapshot = snapshot.relex(Flexr::Runtime::Edit.new(start_byte: 6, end_byte: 6, replacement: "2."))
    error = snapshot.lex_error_from(snapshot.tokens.each_with_index.find { |token, _| token.type == :error }.last)

    expect(error).to have_attributes(byte_pos: 7, line: 1, message: 'unexpected byte "."')
    expect(error.diagnostic.help).to eq('no token can start with "." here in state :tag')
  end

  it "rescans the document only for actions with unknown effects" do
    rules = "[a-z]+  emit :W\n[0-9]+  emit :N, text.to_i\n[$][a-z]+  emit :V, text[1..]\n[<]  push :tag\n<tag>[a-z]+  emit :T, \"<\#{text}>\"\n<tag>>  pop\n\\s+  skip"
    tokens = {"W" => "variable", "N" => "number", "T" => "type"}
    data = ->(messages) { messages.find { |message| message["id"] == 2 }.dig("result", "data") }

    _status, messages, errors = session(rules, tokens, "a 1\nb c>\nd <e> 2", edits: [[1, 0, 0, "<"], [0, 2, 3, "22"]])
    expect(errors).to eq("")
    expect(data.call(messages)).to eq(data.call(session(rules, tokens, "a 22\n<b c>\nd <e> 2")[1]))

    _status, _messages, errors = session("#{rules}\n;  { emit :N, Time.now }", tokens, "a")
    expect(errors).to match(/\Aflexr lsp: the actions at \S+lexer\.flexr:10 require full scans/)
  end

  it "keeps running when an action raises" do
    status, messages, errors = session("[a-z]+  { emit :W, 1 / 0 }\n\\s+  skip", {"W" => "variable"}, "ab")

    expect(status).to eq(0)
    expect(errors).to include("flexr lsp: divided by 0")
    expect(messages.filter_map { |message| message["id"] }).to eq([1, 2, 3])
    expect(messages.last).to include("result" => nil)
  end

  it "applies later edits to the text for which an action raised" do
    rules = "[0-9]+  emit :N, Integer(text)\n[a-z]+  emit :W\n\\s+  skip"
    tokens = {"N" => "number", "W" => "variable"}
    answer = ->(messages) { messages.find { |message| message["id"] == 2 } }
    expected = answer.call(session(rules, tokens, "10 ab 7")[1]).fetch("result").fetch("data")

    [["1 ab 7", [[0, 0, 1, "09"], [0, 0, 0, "0"], [0, 0, 3, "10"]]], ["09 ab 7", [[0, 0, 2, "10"]]]].each do |text, edits|
      expect(answer.call(session(rules, tokens, text, edits: edits)[1]).dig("result", "data")).to eq(expected)
    end
    _status, messages, errors = session(rules, tokens, "1 ab 7", edits: [[0, 0, 1, "09"]])
    expect(answer.call(messages).dig("error", "message")).to eq('the lexer raised ArgumentError: invalid value for Integer(): "09"')
    expect(errors).to include("flexr lsp: invalid value for Integer()")

    _status, messages, errors = session(rules, tokens, "! 1 ab", edits: [[0, 2, 3, "09"]])
    published = messages.select { |message| message["method"] == "textDocument/publishDiagnostics" }
    expect(published.map { |message| message.dig("params", "diagnostics").size }).to eq([1, 0])
    expect(errors).not_to include("undefined method")
  end

  it "rejects Ruby files passed to --spec without loading them" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.rb")
      map = File.join(directory, "tokens.json")
      File.write(path, 'raise "Ruby source was executed"')
      File.write(map, "{}")
      _, error, status = Open3.capture3(RbConfig.ruby, "exe/flexr", "lsp", "--spec", path, "--token-map", map)
      expect(status).not_to be_success
      expect(error).to include("--spec", ".flexr", ".lex", ".l")
      expect(error).not_to include("Ruby source was executed")
    end
  end

  it "loads the class named by the rule file even when it requires a child lexer" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.lex")
      map = File.join(directory, "tokens.json")
      File.write(File.join(directory, "child.rb"), "class ChildLexer < Flexr::Lexer; end")
      File.write(path, <<~RULES)
        %%
        a  emit :A
        %%
        require_relative "child"
        module Example
          class ParentLexer < Flexr::Lexer
          end
        end
      RULES
      File.write(map, "{}")
      _, error, status = Open3.capture3(RbConfig.ruby, "exe/flexr", "lsp", "--spec", path, "--token-map", map)
      expect(status).to be_success, error
    end
  end

  it "requires a generated lexer for --generated" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.rb")
      map = File.join(directory, "tokens.json")
      File.write(path, 'class RuntimeOnlyLexer < Flexr::Lexer; rule("a", emit: :A); end')
      File.write(map, "{}")
      _, error, status = Open3.capture3(RbConfig.ruby, "exe/flexr", "lsp", "--generated", path, "--token-map", map)
      expect(status).not_to be_success
      expect(error).to include("--generated")
    end
  end

  %w[spec generated].each do |mode|
    it "applies a UTF-16 edit inside a multiline token and returns full, delta, and range results via --#{mode}" do
      Dir.mktmpdir do |directory|
        spec = File.join(directory, "lexer.flexr")
        map = File.join(directory, "tokens.json")
        File.write(spec, <<~LEXER)
          %%
          [a-z]+         emit :NAME
          ["][^"]*["]    emit :STRING
          "="            skip
          %%
          class LspFixtureLexer < Flexr::Lexer
          end
        LEXER
        File.write(map, JSON.generate(tokens: { NAME: "variable", STRING: "string" }))
        if mode == "generated"
          generated = File.join(directory, "lexer.rb")
          File.binwrite(generated, Flexr::Generator.new(spec).generate)
          spec = generated
        end
        Open3.popen3(RbConfig.ruby, "exe/flexr", "lsp", "--#{mode}", spec, "--token-map", map) do |stdin, stdout, stderr, process|
          stdin.binmode
          stdout.binmode
          stdout.timeout = 10
          send_message(stdin, "initialize", {capabilities: {}}, id: 1)
          capabilities = result(stdout, 1).fetch("capabilities")
          expect(capabilities).to include("positionEncoding" => "utf-16")
          types = capabilities.fetch("semanticTokensProvider").fetch("legend").fetch("tokenTypes")
          variable = types.index("variable")
          string = types.index("string")
          send_message(stdin, "initialized")
          uri = "file:///lsp-fixture"
          document = {uri: uri}
          send_message(stdin, "textDocument/didOpen", {textDocument: document.merge(version: 1, text: "a=\"x😀\nzz\"")})
          send_message(stdin, "textDocument/semanticTokens/full", {textDocument: document}, id: 2)
          original = result(stdout, 2)
          expect(original.fetch("data")).to eq([0, 0, 1, variable, 0, 0, 2, 4, string, 0, 1, 0, 3, string, 0])

          range = {start: {line: 0, character: 4}, end: {line: 0, character: 6}}
          send_message(stdin, "textDocument/didChange", {
                         textDocument: document.merge(version: 2), contentChanges: [{range: range, text: "a"}]
                       })
          send_message(stdin, "textDocument/semanticTokens/full/delta", {
                         textDocument: document, previousResultId: original.fetch("resultId")
                       }, id: 3)
          data = original.fetch("data").dup
          result(stdout, 3).fetch("edits").reverse_each do |edit|
            data[edit.fetch("start"), edit.fetch("deleteCount")] = edit.fetch("data", [])
          end
          send_message(stdin, "textDocument/semanticTokens/full", {textDocument: document}, id: 4)
          expect(data).to eq(result(stdout, 4).fetch("data"))
          expect(data).to eq([0, 0, 1, variable, 0, 0, 2, 3, string, 0, 1, 0, 3, string, 0])
          send_message(stdin, "textDocument/semanticTokens/range", {
                         textDocument: document, range: {start: {line: 1, character: 0}, end: {line: 1, character: 3}}
                       }, id: 5)
          expect(result(stdout, 5).fetch("data")).to eq([1, 0, 3, string, 0])
          send_message(stdin, "textDocument/didChange", {
                         textDocument: document.merge(version: 3), contentChanges: [{text: "a=!"}]
                       })
          diagnostic = receive(stdout).fetch("params").fetch("diagnostics").fetch(0)
          expect(diagnostic.fetch("range")).to eq(
            "start" => { "line" => 0, "character" => 2 }, "end" => { "line" => 0, "character" => 3 }
          )
          send_message(stdin, "textDocument/didChange", {
                         textDocument: document.merge(version: 4), contentChanges: [
                           {range: {start: {line: 0, character: 2}, end: {line: 0, character: 3}}, text: "\"z\""},
                           {range: {start: {line: 0, character: 0}, end: {line: 0, character: 1}}, text: "bc"}
                         ]
                       })
          expect(receive(stdout).fetch("params").fetch("diagnostics")).to eq([])
          send_message(stdin, "textDocument/semanticTokens/full/delta", {
                         textDocument: document, previousResultId: original.fetch("resultId")
                       }, id: 6)
          expect(result(stdout, 6).fetch("data")).to eq([0, 0, 2, variable, 0, 0, 3, 3, string, 0])
          send_message(stdin, "textDocument/didClose", {textDocument: document})
          expect(receive(stdout).fetch("params").fetch("diagnostics")).to eq([])
          send_message(stdin, "shutdown", {}, id: 7)
          expect(result(stdout, 7)).to be_nil
          send_message(stdin, "exit")
          expect(process.value).to be_success, stderr.read
        end
      end
    end
  end
end

RSpec.describe Flexr::LSP::Document do
  it "gives tokens of every channel, clipped ranges, and the details of errors" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule(/#[^\n]*/, emit: :COMMENT, channel: :comments)
      rule(/\s+/, skip: true)
    end
    mapping = {"tokens" => {WORD: 0}, "channels" => {comments: 1}}
    open = ->(version) { described_class.new(lexer, {"uri" => "file:///a", "version" => version, "text" => "ab #x\ncd !é"}, "utf-16", mapping, pure_actions: false) }
    position = ->(line, character) { {"line" => line, "character" => character} }
    document = open.call(1)
    data = [0, 0, 2, 0, 0, 0, 3, 2, 1, 0, 1, 0, 2, 0, 0]

    expect(document.full[:data]).to eq(data)
    expect(document.delta("unknown")[:data]).to eq(data)
    expect(document.range("start" => position[0, 1], "end" => position[0, 4])).to eq(data: [0, 1, 1, 0, 0, 0, 2, 1, 1, 0])
    expect(document.range("start" => position[0, 2], "end" => position[0, 3])).to eq(data: [])
    expect { document.range("start" => position[1, 0], "end" => position[0, 0]) }.to raise_error(ArgumentError, /precedes/)
    expect { open.call("1") }.to raise_error(ArgumentError, /version/)
    first, second = document.diagnostics
    expect(first).to include(severity: 1, message: 'unexpected byte "!"', code: "FLEXR-E000")
    expect(first[:data][:expectedBytes]).to include(97..122)
    expect(second).to include(severity: 1, message: 'unexpected input "é"')
    expect(second).not_to include(:code)
  end

  it "sends only the lines around an edit in a delta" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule(/\s+/, skip: true)
    end
    document = described_class.new(lexer, {"uri" => "file:///a", "version" => 1, "text" => "ab cd\n" * 50}, "utf-16", {"tokens" => {WORD: 0}, "channels" => {}}, pure_actions: true)
    id = document.full[:resultId]
    at = {"line" => 20, "character" => 0}
    changed = document.change([{"range" => {"start" => at, "end" => at}, "text" => "x y"}], 7)

    expect(changed.version).to eq(7)
    expect(changed.delta(id)[:edits]).to match([a_hash_including(start: 200, deleteCount: be <= 15)])
  end

  it "gives the results of a new document after random edits, in every position encoding" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule(/"[^"]*"/, emit: :STRING)
      rule(/\s+/, skip: true)
      rule(/</) { push_state :tag }
      state(:tag) do
        rule(/[a-z]+/, emit: :NAME)
        rule(/>/) { pop }
      end
    end
    mapping = {"tokens" => {WORD: 0, STRING: 1, error: 2}, "channels" => {}}
    pieces = ["a", "bc", "x\ny", "<x\ny>\nz", "\n", "\r\n", "\r", "é", "😀", "\"", "<", ">", " ", "!", ""]
    random = Random.new(1)

    %w[utf-8 utf-16 utf-32].cycle(10) do |encoding|
      open = ->(text) { described_class.new(lexer, {"uri" => "file:///a", "version" => 1, "text" => text}, encoding, mapping, pure_actions: true) }
      text = Array.new(12) { pieces.sample(random: random) }.join
      document = open.call(text)
      id, data = document.full.values_at(:resultId, :data)
      edits = [text]
      8.times do |version|
        positions = Flexr::TextPositions.new(text, encoding)
        starts = text.each_char.reduce([0]) { |offsets, char| offsets << (offsets.last + char.bytesize) }
        first, last = Array.new(2) { starts.sample(random: random) }.minmax.map do |offset|
          line, character = positions.position(offset)
          {"line" => line, "character" => character}
        end
        replacement = pieces.sample(random: random)
        text = text.byteslice(0, positions.offset(first)) + replacement + text.byteslice(positions.offset(last)..)
        document = document.change([{"range" => {"start" => first, "end" => last}, "text" => replacement}], version)
        edits << [first, last, replacement]
        fresh = open.call(text)

        expect(document.diagnostics).to eq(fresh.diagnostics), "#{encoding} #{edits.inspect}"
        next if random.rand(3).zero?

        id, changes = document.delta(id).values_at(:resultId, :edits)
        data = changes.reduce(data) { |old, edit| old.take(edit[:start]) + edit[:data] + old.drop(edit[:start] + edit[:deleteCount]) }
        expect(data).to eq(fresh.full[:data]), "#{encoding} #{edits.inspect}"
      end
    end
  end
end

RSpec.describe Flexr::LSP::Transport do
  it "reads and writes exact frame bytes on streams that translate newlines" do
    message = {"jsonrpc" => "2.0", "id" => 1, "result" => "😀"}
    body = JSON.generate(message)
    frame = "Content-Length: #{body.bytesize}\r\n\r\n#{body}".b

    Dir.mktmpdir do |directory|
      path = File.join(directory, "frame")
      File.open(path, "w:UTF-8", crlf_newline: true) do |output|
        described_class.new(StringIO.new, output).write(message)
      end
      expect(File.binread(path)).to eq(frame)

      File.open(path, "r:UTF-8", universal_newline: true) do |input|
        expect(described_class.new(input, StringIO.new).read).to eq(message)
      end
    end
  end
end

RSpec.describe Flexr::LSP::Transport do
  def read(bytes)
    described_class.new(StringIO.new(bytes.b), StringIO.new).read
  end

  it "ignores other headers and reads one message at a time" do
    transport = described_class.new(StringIO.new("content-length:  2\r\nContent-Type: x\r\n\r\n{}Content-Length: 3\r\n\r\n[1]".b), StringIO.new)
    expect(Array.new(3) { transport.read }).to eq([{}, [1], :eof])
    expect(read("Content-Length: 010\r\n\r\n[1,2,3,42]")).to eq([1, 2, 3, 42])
    expect(read("X: #{'x' * 20_000}\r\nContent-Length: 2\r\n\r\n{}")).to eq({})
    expect(read("Content-Length: 2\r\n")).to eq(:eof)
  end

  it "rejects broken frames" do
    limit = 16 * 1024 * 1024
    {
      "Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}" => "duplicate Content-Length",
      "\r\n{}" => "invalid Content-Length", "Content-Length: 0\r\n\r\n" => "invalid Content-Length",
      "Content-Length: #{limit + 1}\r\n\r\n" => "invalid Content-Length", "Content-Length: #{limit}\r\n\r\n{}" => "truncated message body",
      "Content-Length: 1\r\n\r\n" => "truncated message body"
    }.each { |bytes, message| expect { read(bytes) }.to raise_error(described_class::FrameError, message) }
    expect(read("Content-Length: 1\r\n\r\n1")).to eq(1)
  end

  it "flushes each message" do
    output = StringIO.new
    expect(output).to receive(:flush).twice
    transport = described_class.new(StringIO.new, output)
    2.times { transport.write({}) }
  end
end

RSpec.describe Flexr::TextPositions do
  it "reindexes a CR and LF that meet after deleting a line's text" do
    positions = described_class.new("a\rx\nb", "utf-16")
    edited = positions.reindex("a\r\nb", 2, 3, "")

    expect(edited.position(3)).to eq([1, 0])
    expect(edited.offset("line" => 1, "character" => 1)).to eq(4)
  end

  it "converts UTF-8, UTF-16, and UTF-32 positions across CRLF and CR separators" do
    source = "a😀é\r\nb\rc"
    { "utf-8" => [1, 5, 7], "utf-16" => [1, 3, 4], "utf-32" => [1, 2, 3] }.each do |encoding, columns|
      positions = described_class.new(source, encoding)
      [1, 5, 7].zip(columns).each do |offset, column|
        expect(positions.position(offset)).to eq([0, column])
        expect(positions.offset("line" => 0, "character" => column)).to eq(offset)
      end
      expect(positions.position(9)).to eq([1, 0])
      expect(positions.position(11)).to eq([2, 0])
      expect(positions.offset("line" => 0, "character" => 100)).to eq(7)
    end
    positions = described_class.new(source, "utf-16")
    expect { positions.offset("line" => 0, "character" => 2) }.to raise_error(ArgumentError, /surrogate/)
    expect { described_class.new(source, "utf-8").offset("line" => 0, "character" => 2) }.to raise_error(ArgumentError, /splits a UTF-8/)
    expect { positions.offset("line" => 3, "character" => 0) }.to raise_error(ArgumentError, /outside the document/)
    expect { positions.offset("line" => -1, "character" => 0) }.to raise_error(ArgumentError, /nonnegative/)
  end
end
