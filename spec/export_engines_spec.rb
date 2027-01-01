# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"

# Runs exported grammars in the editor engines and compares highlighted byte ranges with Flexr tokens.
RSpec.describe "exported grammars in editor engines" do
  support = File.expand_path("support/export_engines", __dir__)

  corpus = <<~'SPEC'
    %keywords IDENT "def" => :KEYWORD "né" => :KEYWORD
    %%
    [0-9]+  emit :NUMBER
    [0-9]+\.[0-9]+  [priority: 1] emit :FLOAT
    (?i:0x[0-9a-f]+)  [priority: 1] emit :HEX
    (?i:is|key)  emit :KEYWORD
    [a-zA-Z_é🙂]+  emit :IDENT
    \"(?:\\.|[^"\\])*\"  emit :STRING
    '(?:''|[^'])*'  emit :STRING
    "/*"(?~"*/")"*/"  emit :COMMENT
    [#].*  emit :LINE_COMMENT
    [-+=*]  emit :OPERATOR
    [ \t]+  skip
    \n  skip
  SPEC
  documents = [
    "x = 0XAbC + 1.5 * 42 # note\u2028still a comment\n0x 12\n",
    "s = \"multi\nline \\\" é🙂\" /* block\ncomment 🙂 */ é🙂_id = 0x1f",
    "/* a\n\n*/\"\"\n\"\\\\\" ** 1.0",
    "is isé KEY keys\nkey\niſ iſ_a Key",
    "def defs né née\ndef",
    "x = '' 'It''s\n''two'' lines''' '\"' 1"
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

  def source_for(body) = "%token_kind struct\n#{body}\n%%\nmodule Paint\n  class Lexer < Flexr::Lexer\n  end\nend\n"

  def export(target, body, mapping, *options)
    path = File.join(@directory, "paint.flexr")
    File.binwrite(path, source_for(body))
    map = File.join(@directory, "tokens.json")
    File.binwrite(map, JSON.generate(tokens: mapping))
    out = StringIO.new
    err = StringIO.new
    status = Flexr::CLI.run(["export", path, "--to", target, "--token-map", map, *options], out: out, err: err)
    expect(status).to eq(0), err.string
    JSON.parse(out.string)
  end

  def expected_scopes(body, document, mapping)
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("paint.flexr", source_for(body)))
    lexer = scope::Paint::Lexer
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

      it "looks a few characters ahead where an earlier rule wins ties" do
        body = "%keywords IDENT \"if\" => :KEYWORD\n%%\n[0-9]+  emit :NUMBER\n[0-9]+(\\.[0-9]+)?([eE][-+]?[0-9]+)?  emit :FLOAT\n" \
          "[a-z]+(-[a-z\u00e9]+)*  emit :IDENT\n[-.+]  emit :OPERATOR\n[ \\n]  skip"
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping)
        document = "12 12.5 1. 3e+10 4e 5e- if-\u00e9 if- 10.25\n7."

        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(runs(expected_scopes(body, document, mapping), document))
      end

      it "looks at the text after a part of a match" do
        body = <<~'SPEC'
          %x str
          %%
          \"  push :str; emit :DELIMITER
          (?!end)[a-z]+  emit :IDENT
          end  emit :KEYWORD
          [-}]  emit :OPERATOR
          [ \n]  skip
          <str>(?:[^"#\n]|#(?!\{))+  emit :CONTENTS
          <str>\n  skip
          <str>"#{"  emit :OPERATOR
          <str>\"  pop; emit :DELIMITER
        SPEC
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping)
        document = "ab \"x#y#\n#\#{z#\" end\nen - \"#\""

        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(runs(expected_scopes(body, document, mapping), document))
      end

      it "looks at the text after a match on the same line" do
        body = "%%\n(if|end)\\b  emit :KEYWORD\n[a-z]+(?=[ ]*\\()  emit :FLOAT\n[a-z]+/\":\"  emit :STRING\n[a-z]+$  emit :CONTENTS\n" \
          "[0-9]+(?=[ ]*$)  emit :NUMBER\n[0-9]+(?=[a-z]|$)  emit :HEX\n[0-9]  emit :KEYWORD\n[a-z\u00e9]+  emit :IDENT\n-(?!-)  emit :OPERATOR\n-{2}[^\\n]*$  emit :COMMENT\n[(: ]  emit :DELIMITER\n\\n  skip"
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping)
        document = "if iffy if\u00e9 f (end g(\na:b c\n\n-a -- d: e\nif\n12  \n34a 5\n67"

        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(runs(expected_scopes(body, document, mapping), document))
      end

      it "tries the choices of a rule on every line" do
        body = "%%\n'[^']*'|\\\"[^\"]*\\\"  emit :STRING\n-?(0|[1-9][0-9]*)  emit :NUMBER\n-?(0|[1-9][0-9]*)(\\.[0-9]+)?  emit :FLOAT\n" \
          "[^{'\"0-9-]+|\"{\"  emit :CONTENTS"
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping)
        document = "ab\n{c 'd\"\n e' \"f'\n\n\"\n00 10.5{-0.25\n x -7"

        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(runs(expected_scopes(body, document, mapping), document))
      end

      it "ends closed blocks where Flexr does with --allow-unclosed" do
        body = "%%\n\\/\\*(?~\\*\\/)\\*\\/  emit :COMMENT\n\\\"\\\"\\\"(?~\\\"\\\"\\\")\\\"\\\"\\\"  emit :STRING\n\\\"[^\\\"\\n]*\\\"  emit :CONTENTS\n" \
          "[\\/*]  emit :OPERATOR\n[a-z]+  emit :IDENT\n[ \\n]  skip"
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping, "--allow-unclosed")
        document = "a / b /* c\n / \"\"\" */ * \"\"\"\"d\"\" /*\n\"\"\"\"\" \"e\" \"\" /**/x\n\"\"\"\"\"\" f"

        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(runs(expected_scopes(body, document, mapping), document))
      end

      it "ends blocks and strings where Flexr does, however the rule is written" do
        body = "%%\n\\/\\*(.|\\n)*?\\*\\/  emit :COMMENT\n" \
          "\\\"\\\"\\\"([^\"\\\\]|\\\\(.|\\n)|\\\"{1,2}([^\"\\\\]|\\\\(.|\\n)))*\\\"\\\"\\\"  emit :STRING\n" \
          "'[^'\\\\]*(\\\\(.|\\n)[^'\\\\]*)*'  emit :CONTENTS\n[a-z]+  emit :IDENT\n[ \\n]  skip"
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping)
        document = "a /* b\n **/ c \"\"\"d\"\" \\\"\"\"\\\n\"\"\"e 'f\\'\n\\\n'g\"\"\"\\\\\"\"\"/**/ ''h"

        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(runs(expected_scopes(body, document, mapping), document))
      end

      it "resumes a character run on the next line" do
        body = "%%\n[ \\t\\n]+  emit :SPACE\n[a-z]+  emit :IDENT"
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping)
        document = "ab \n\n\t cd\n  \nef \n"

        expected = runs(expected_scopes(body, document, mapping), document)
        expect(expected.map(&:last)).to include(mapping.fetch(:SPACE))
        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(expected)
      end

      it "keeps named pushes and pops through 128 levels across lines" do
        body = <<~'SPEC'
          %x nested
          %%
          "("  push :nested; emit :DELIMITER
          "x"  emit :IDENT
          <nested>"("  push :nested; emit :DELIMITER
          <nested>")"  pop; emit :DELIMITER
          <nested>"x"  emit :CONTENTS
          <nested>\n  skip
        SPEC
        mapping = scopes.fetch(target)
        grammar = export(target, body, mapping)
        openers = "(" * 128
        closers = ")" * 128
        document = "#{openers}x\n#{closers}x"

        expected = runs(expected_scopes(body, document, mapping), document)
        expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(expected)
      end

      it "follows states that flex rules switch, and states inside each other" do
        body = <<~'SPEC'
          %x comment quoted
          %%
          [a-z]+  emit :IDENT
          [ \n]  skip
          "/*"  begin_state :comment; emit :DELIMITER
          "/"  emit :OPERATOR
          <comment>[^*]+|"*"  emit :COMMENT
          <comment>"*/"  begin_state :initial; emit :DELIMITER
        SPEC
        nested = <<~'SPEC'
          %x quoted
          %%
          [a-z]+  emit :IDENT
          [ \n]  skip
          [{]  push :initial; emit :DELIMITER
          [}]  pop; emit :DELIMITER
          \"  push :quoted; emit :STRING
          <quoted>\"  pop; emit :STRING
          <quoted>\\1  pop; skip
          <quoted>[^"\\#]+|#|\\.  emit :CONTENTS
          <quoted>"#{"  push :initial; emit :OPERATOR
        SPEC
        mapping = scopes.fetch(target)
        { body => "a/b /* c\n**d*/e/* */ / f", nested => "}a \"b#c\n\#{d {\"e\"} \"\\1f}\\\"g\" h}\ni" }.each do |rules, document|
          grammar = export(target, rules, mapping)
          expect(runs(engine_scopes(engine, script, grammar, document), document)).to eq(runs(expected_scopes(rules, document, mapping), document))
        end
      end

      if target == "textmate"
        it "reproduces visible highlighting caused by a synthetic final line feed" do
          mapping = scopes.fetch(target)
          body = "%%\nx  emit :IDENT"
          grammar = export(target, body, mapping)
          expect(runs(engine_scopes(engine, script, grammar, "x"), "x")).to eq([["x", mapping.fetch(:IDENT)]])

          grammar.dig("repository", "initial", "patterns").unshift("match" => 'x\n', "name" => mapping.fetch(:KEYWORD))
          expect(runs(engine_scopes(engine, script, grammar, "x"), "x")).to eq([["x", mapping.fetch(:KEYWORD)]])
        end
      else
        it "matches a terminal line feed only when the document has one" do
          mapping = scopes.fetch(target)
          body = <<~'SPEC'
            %%
            x\n  [priority: 1] emit :KEYWORD
            "x"  emit :IDENT
          SPEC
          grammar = export(target, body, mapping)
          expect(runs(engine_scopes(engine, script, grammar, "x\r\nx"), "x\nx")).to eq([
            ["x", mapping.fetch(:KEYWORD)], ["\n", :line_feed], ["x", mapping.fetch(:IDENT)]
          ])
        end

        it "follows pushed, switched, and popped states across lines" do
          body = <<~'SPEC'
            %x quoted loud
            %%
            [a-z]+  emit :IDENT
            [ \n]  skip
            \"  push :quoted; emit :DELIMITER
            <quoted>[a-z ]+  emit :CONTENTS
            <quoted>\n  emit :CONTENTS
            <quoted>!  begin_state :loud; emit :OPERATOR
            <quoted>\"  pop; emit :DELIMITER
            <loud>[a-z]+  emit :IDENT
            <loud>\"  pop; emit :DELIMITER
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
