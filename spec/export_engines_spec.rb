# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"

# Runs exported grammars in the editor engines and compares highlighted byte ranges with Flexr tokens.
# Set FLEXR_TEXTMATE_ENGINES to a directory containing the vscode-textmate and vscode-oniguruma packages,
# and FLEXR_MONARCH_DIR to monaco-editor/esm/vs/editor/standalone/common/monarch.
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
      IDENT: "variable.other", STRING: "string.quoted.double", COMMENT: "comment.block",
      LINE_COMMENT: "comment.line", OPERATOR: "keyword.operator", DELIMITER: "punctuation", CONTENTS: "string",
      SPACE: "punctuation.whitespace"
    },
    "monarch" => {
      NUMBER: "number", FLOAT: "number.float", HEX: "number.hex", IDENT: "identifier", STRING: "string",
      COMMENT: "comment", LINE_COMMENT: "comment.line", OPERATOR: "operator", DELIMITER: "delimiter",
      CONTENTS: "string.inner", SPACE: "white"
    }
  }
  engines = {
    "textmate" => [ENV.fetch("FLEXR_TEXTMATE_ENGINES", nil), File.join(support, "textmate.cjs")],
    "monarch" => [ENV.fetch("FLEXR_MONARCH_DIR", nil), File.join(support, "monarch.mjs")]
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

  def engine_scopes(engine, script, grammar, document)
    lines = document.split("\n", -1)
    eols = lines.each_index.map { |index| index < lines.length - 1 }
    output, errors, status = Open3.capture3("node", script, engine, stdin_data: JSON.generate(grammar: grammar, lines: lines, eols: eols))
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

  engines.each do |target, (engine, script)|
    context target do
      before do
        skip "set #{target == 'textmate' ? 'FLEXR_TEXTMATE_ENGINES' : 'FLEXR_MONARCH_DIR'} to run #{target} engine checks" unless engine
        skip "Node.js is required" unless system("node", "--version", out: File::NULL, err: File::NULL)
      end

      documents.each_with_index do |document, index|
        it "highlights the same byte ranges as Flexr for document #{index}" do
          mapping = scopes.fetch(target)
          grammar = export(target, corpus, mapping)

          expected = runs(expected_scopes(corpus, document, mapping), document)
          expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(expected)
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

      if target == "monarch"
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
