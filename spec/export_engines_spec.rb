# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"

# Runs exported grammars in the editor engines and compares highlighted byte ranges with Flexr tokens.
RSpec.describe "exported grammars in editor engines" do
  support = File.expand_path("support/export_engines", __dir__)

  corpus = <<~'SPEC'
    token_kind :struct
    rule(/[0-9]+/, emit: :NUMBER)
    rule(/[0-9]+\.[0-9]+/, emit: :FLOAT, priority: 1)
    rule(/0x[0-9a-f]+/i, emit: :HEX, priority: 1)
    rule(/[a-zA-Z_é🙂]+/, emit: :IDENT)
    rule(/"(?:\\.|[^"\\])*"/, emit: :STRING)
    rule(pattern("/*") + upto("*/"), emit: :COMMENT)
    rule(/#.*/, emit: :LINE_COMMENT)
    rule(/[-+=*]/, emit: :OPERATOR)
    rule(/[ \t]+/, skip: true)
    rule(/\n/, skip: true)
  SPEC
  documents = [
    "x = 0XAbC + 1.5 * 42 # note\u2028still a comment\n0x 12\n",
    "s = \"multi\nline \\\" é🙂\" /* block\ncomment 🙂 */ é🙂_id = 0x1f",
    "/* a\n\n*/\"\"\n\"\\\\\" ** 1.0"
  ]
  scopes = {
    "textmate" => {
      NUMBER: "constant.numeric.integer", FLOAT: "constant.numeric.float", HEX: "constant.numeric.hex",
      IDENT: "variable.other", KEYWORD: "keyword.control", STRING: "string.quoted.double", COMMENT: "comment.block",
      LINE_COMMENT: "comment.line", OPERATOR: "keyword.operator", DELIMITER: "punctuation", CONTENTS: "string",
      SPACE: "punctuation.whitespace"
    },
    "monarch" => {
      NUMBER: "number", FLOAT: "number.float", HEX: "number.hex", IDENT: "identifier", KEYWORD: "keyword", STRING: "string",
      COMMENT: "comment", LINE_COMMENT: "comment.line", OPERATOR: "operator", DELIMITER: "delimiter",
      CONTENTS: "string.inner", SPACE: "white"
    }
  }
  installed = File.join(support, "node_modules")
  required = ENV["FLEXR_REQUIRE_EDITOR_ENGINES"] == "1"
  engines = {
    "textmate" => [ENV.fetch("FLEXR_TEXTMATE_ENGINES", installed), File.join(support, "textmate.cjs"), "vscode-textmate/release/main.js"],
    "monarch" => [ENV.fetch("FLEXR_MONARCH_DIR", File.join(installed, "monaco-editor/esm/vs/editor/standalone/common/monarch")),
                  File.join(support, "monarch.mjs"), "monarchLexer.js"]
  }

  around do |example|
    Dir.mktmpdir("flexr-engines-") do |directory|
      @directory = directory
      example.run
    end
  end

  def source_for(body) = "module Paint\n  class Lexer < Flexr::Lexer\n#{body}\n  end\nend\n"

  def export(target, body, mapping)
    path = File.join(@directory, "paint.flexr.rb")
    File.binwrite(path, source_for(body))
    map = File.join(@directory, "tokens.json")
    File.binwrite(map, JSON.generate(tokens: mapping))
    out = StringIO.new
    err = StringIO.new
    status = Flexr::CLI.run(["export", path, "--to", target, "--token-map", map], out: out, err: err)
    expect(status).to eq(0), err.string
    JSON.parse(out.string)
  end

  def expected_scopes(body, document, mapping)
    scope = Module.new
    scope.module_eval(source_for(body))
    lexer = scope.const_get(:Paint, false).const_get(:Lexer, false)
    scopes = Array.new(document.bytesize)
    lexer.new(document).tokens.each do |token|
      (token.location.byte_begin...token.location.byte_end).each { |byte| scopes[byte] = mapping.fetch(token.type) }
    end
    scopes
  end

  def normalize_line_endings(document) = document.gsub(/\r\n?/, "\n")

  def engine_scopes(engine, script, grammar, document)
    lines = normalize_line_endings(document).split("\n", -1)
    eols = lines.each_index.map { |index| index < lines.length - 1 }
    output, errors, status = Open3.capture3(ENV.fetch("FLEXR_NODE", "node"), script, engine, stdin_data: JSON.generate(grammar: grammar, lines: lines, eols: eols))
    raise "#{script} failed: #{errors}" unless status.success?

    scopes = []
    JSON.parse(output).each_with_index do |tokens, index|
      text = lines.fetch(index) + (eols.fetch(index) ? "\n" : "")
      bytes = [0]
      text.each_char do |character|
        last = bytes.last + character.bytesize
        (character.ord > 0xffff ? 2 : 1).times { bytes << last }
      end
      line = Array.new(text.bytesize)
      tokens.each do |first, last, scope|
        first = bytes.fetch([first, bytes.length - 1].min)
        last = bytes.fetch([last, bytes.length - 1].min)
        (first...last).each { |byte| line[byte] = scope }
      end
      scopes.concat(line)
    end
    scopes
  end

  # Editors do not draw line feeds, and Monarch does not start a token at one, so line feeds are not compared.
  def runs(scopes, document)
    scopes = scopes.each_with_index.map { |scope, byte| document.getbyte(byte) == 0x0a ? :line_feed : scope }
    scopes.each_with_index.chunk_while { |(left, _), (right, _)| left == right }.map do |run|
      first = run.first.last
      [document.byteslice(first, run.length), run.first.first]
    end
  end

  engines.each do |target, (engine, script, entrypoint)|
    context target do
      before do
        missing = if !File.file?(File.join(engine, entrypoint))
          "Install the editor engines with npm ci --prefix spec/support/export_engines"
        elsif !system(ENV.fetch("FLEXR_NODE", "node"), "--version", out: File::NULL, err: File::NULL)
          "Node.js is required"
        end
        raise missing if missing && required
        skip missing if missing
      end

      documents.each_with_index do |document, index|
        it "highlights the same byte ranges as Flexr for document #{index}" do
          mapping = scopes.fetch(target)
          grammar = export(target, corpus, mapping)

          ["\n", "\r\n", "\r"].product([false, true]).each do |separator, final_newline|
            raw = document.delete_suffix("\n").gsub("\n", separator)
            raw += separator if final_newline
            normalized = normalize_line_endings(raw)
            expected = runs(expected_scopes(corpus, normalized, mapping), normalized)
            expect(runs(engine_scopes(engine, script, grammar, raw), normalized)).to eq(expected),
              "#{target} differs for endings #{separator.inspect} and final newline #{final_newline}"
          end
        end
      end

      it "resumes a character run on the next line" do
        body = "token_kind :struct\nrule(/[ \\t\\n]+/, emit: :SPACE)\nrule(/[a-z]+/, emit: :IDENT)"
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping)
        document = "ab \n\n\t cd\n  \nef \n"

        expected = runs(expected_scopes(body, document, mapping), document)
        expect(expected.map(&:last)).to include(mapping.fetch(:SPACE))
        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(expected)
      end

      if target == "textmate"
        it "reproduces visible highlighting caused by a synthetic final line feed" do
          mapping = scopes.fetch(target)
          body = 'rule("x", emit: :IDENT)'
          grammar = export(target, body, mapping)
          expect(runs(engine_scopes(engine, script, grammar, "x"), "x")).to eq([["x", mapping.fetch(:IDENT)]])

          grammar.dig("repository", "initial", "patterns").unshift("match" => 'x\n', "name" => mapping.fetch(:KEYWORD))
          expect(runs(engine_scopes(engine, script, grammar, "x"), "x")).to eq([["x", mapping.fetch(:KEYWORD)]])
        end
      else
        it "matches a terminal line feed only when the document has one" do
          mapping = scopes.fetch(target)
          body = <<~'SPEC'
            token_kind :struct
            rule(/x\n/, emit: :KEYWORD, priority: 1)
            rule("x", emit: :IDENT)
          SPEC
          grammar = export(target, body, mapping)
          expect(runs(engine_scopes(engine, script, grammar, "x\r\nx"), "x\nx")).to eq([
            ["x", mapping.fetch(:KEYWORD)], ["\n", :line_feed], ["x", mapping.fetch(:IDENT)]
          ])
        end

        it "keeps named pushes and pops through 128 levels across lines" do
          body = <<~'SPEC'
            token_kind :struct
            rule("(") { push :nested; emit :DELIMITER }
            rule("x", emit: :IDENT)
            state(:nested, inclusive: false) do
              rule("(") { push :nested; emit :DELIMITER }
              rule(")") { pop; emit :DELIMITER }
              rule("x", emit: :CONTENTS)
              rule(/\n/, skip: true)
            end
          SPEC
          mapping = scopes.fetch(target)
          grammar = export(target, body, mapping)
          openers = "(" * 128
          closers = ")" * 128
          document = "#{openers}x\n#{closers}x"

          expected = runs(expected_scopes(body, document, mapping), document)
          expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(expected)
        end

        it "follows pushed, switched, and popped states across lines" do
          body = <<~SPEC
            token_kind :struct
            rule(/[a-z]+/, emit: :IDENT)
            rule(/[ \\n]/, skip: true)
            rule('"') { push :quoted; emit :DELIMITER }
            state(:quoted, inclusive: false) do
              rule(/[a-z ]+/, emit: :CONTENTS)
              rule(/\\n/, emit: :CONTENTS)
              rule("!") { begin_state :loud; emit :OPERATOR }
              rule('"') { pop; emit :DELIMITER }
            end
            state(:loud, inclusive: false) do
              rule(/[a-z]+/, emit: :IDENT)
              rule('"') { pop; emit :DELIMITER }
            end
          SPEC
          mapping = scopes.fetch(target)
          grammar = export(target, body, mapping)
          document = "ab \"cd\nef!gh\" ij\n\"k\nl\""

          expected = runs(expected_scopes(body, document, mapping), document)
          expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(expected)
        end
      end
    end
  end
end
