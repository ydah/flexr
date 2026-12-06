# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"

RSpec.describe "editor grammar export" do
  around do |example|
    Dir.mktmpdir("flexr-export-") do |directory|
      @directory = directory
      example.run
    end
  end

  def write_file(name, source)
    path = File.join(@directory, name)
    File.binwrite(path, source)
    path
  end

  def export(target, body, *options)
    @source = "raise 'the specification must not execute'\nmodule Paint\n  class Lexer < Flexr::Lexer\n#{body}\n  end\nend\n"
    path = write_file("paint.flexr.rb", @source)
    out = StringIO.new
    err = StringIO.new
    status = Flexr::CLI.run(["export", path, "--to", target, *options], out: out, err: err)
    [status, out.string, err.string]
  end

  def exported(target, body, *options)
    status, output, errors = export(target, body, *options)
    expect(status).to eq(0), errors
    expect(errors).to be_empty
    JSON.parse(output)
  end

  def diagnostic(target, body, *options)
    status, output, errors = export(target, body, "--format", "json", *options)
    expect(status).not_to eq(0)
    expect(output).to be_empty
    JSON.parse(errors).first
  end

  def located_source(diagnostic)
    first, last = diagnostic.fetch("location")
    @source.byteslice(first...last)
  end

  def node? = system("node", "--version", out: File::NULL, err: File::NULL)

  # Ruby cannot read Oniguruma's \x{...} escapes; they denote the same code points as Onigmo's \u{...}.
  def onigmo(source) = Regexp.new(source.gsub("\\x{", "\\u{"))

  describe "the export framework" do
    it "lists the available targets and rejects an unknown one" do
      expect(Flexr::Export.names).to eq(%w[rouge textmate monarch])
      expect { Flexr::Export.target("vim") }.to raise_error(ArgumentError, /rouge, textmate, or monarch/)

      status, output, errors = export("vim", 'rule("!", emit: :OPERATOR)')
      expect(status).not_to eq(0)
      expect(output).to be_empty
      expect(errors).to include("unsupported export format").and include("rouge, textmate, or monarch")
    end

    it "keeps the Rouge exporter available under its previous name" do
      expect(Flexr::Source::RougeExporter).to be(Flexr::Export.target("rouge"))
    end

    it "describes each target's semantic model and lists every blocker" do
      source = <<~RUBY
        class BlockedLexer < Flexr::Lexer
          rule(/(?<=x)a/, emit: :AFTER_X)
          rule(/b/) { emit(dynamic_token) }
        end
      RUBY
      parsed = Flexr::Source::PrismReader.new(source).read
      scope = Module.new
      scope.module_eval(source)
      compiled = scope.const_get(:BlockedLexer, false).compile!
      %w[rouge textmate monarch].each do |name|
        target = Flexr::Export.target(name).new(parsed, compiled: compiled, backend: :table)
        expect(target.name).to eq(name)
        expect(target.semantics.description).to be_a(String).and match(/first|order/i)
        expect(target.blockers.map(&:code)).to eq(%w[FLEXR-E036 FLEXR-E036])
        expect(target.blockers.map(&:message)).to contain_exactly(match(/lookbehind|context/i), match(/action|opaque/i))
      end

      status, output, errors = export("textmate", source.lines[1..2].join, "--format", "json")
      expect(status).not_to eq(0)
      expect(output).to be_empty
      expect(JSON.parse(errors).length).to eq(2)
    end

    it "validates token maps against the target's naming rules" do
      mapping = write_file("tokens.json", JSON.generate(tokens: { OPERATOR: "Not A Scope" }))
      %w[textmate monarch].each do |target|
        status, output, errors = export(target, 'rule("!", emit: :OPERATOR)', "--token-map", mapping)
        expect(status).not_to eq(0)
        expect(output).to be_empty
        expect(errors.lines.first).to match(/token map tokens.*names/i)
      end
    end
  end

  describe "TextMate" do
    let(:numbers) do
      <<~SPEC
        rule(/[0-9]+/, emit: :NUMBER)
        rule(/[0-9]+\\.[0-9]+/, emit: :FLOAT)
        rule(/ +/, skip: true)
      SPEC
    end

    it "orders patterns by priority, maps scopes, and leaves skipped text unscoped" do
      body = numbers.sub("emit: :FLOAT", "emit: :FLOAT, priority: 1")
      mapping = write_file("tokens.json", JSON.generate(tokens: { FLOAT: "constant.numeric.float.paint" }))
      grammar = exported("textmate", body, "--token-map", mapping)

      expect(grammar.fetch("scopeName")).to eq("source.paint.lexer")
      expect(grammar.fetch("patterns")).to eq([{ "include" => "#initial" }])
      patterns = grammar.dig("repository", "initial", "patterns")
      expect(patterns.map { |pattern| pattern["name"] }).to eq(["constant.numeric.float.paint", "constant.numeric", nil])
      expect(onigmo(patterns.fetch(0).fetch("match")).match("12.5").to_s).to eq("12.5")
      expect(export("textmate", body, "--token-map", mapping)).to eq([0, JSON.pretty_generate(grammar) << "\n", ""])
    end

    it "reports the shortest input where ordered patterns select a different rule" do
      found = diagnostic("textmate", numbers)

      expect(found.fetch("code")).to eq("FLEXR-E036")
      expect(found.fetch("message")).to include("TextMate").and include('"0.0"')
    end

    it "renders case-insensitive rules without regexp flags" do
      grammar = exported("textmate", "rule(/0x[0-9a-f]+/i, emit: :NUMBER)")
      match = grammar.dig("repository", "initial", "patterns", 0, "match")

      expect(match).not_to include("(?i")
      expect(onigmo(match).match("0XaB9").to_s).to eq("0XaB9")
    end

    it "splits a block comment and an escaped string into begin and end patterns" do
      body = <<~'SPEC'
        rule(pattern("/*") + upto("*/"), emit: :COMMENT)
        rule(/"(?:\\.|[^"\\])*"/, emit: :STRING)
        rule(/[ \t]+/, skip: true)
        rule(/\n/, skip: true)
      SPEC
      patterns = exported("textmate", body).dig("repository", "initial", "patterns")

      comment, string = patterns.first(2)
      expect(comment).to include("begin" => "/\\*", "end" => "\\*/", "name" => "comment")
      expect(string).to include("begin" => '"', "end" => '"', "name" => "string.quoted")
      expect(string.fetch("patterns").length).to eq(1)
      escape = onigmo(string.dig("patterns", 0, "match"))
      expect(escape.match('\\"').to_s).to eq('\\"')
      expect(escape.match("\\\n")).to be_nil
    end

    it "rejects a rule that can continue after a line feed" do
      found = diagnostic("textmate", "rule(/x\\n+y/, emit: :IDENT)")

      expect(found.fetch("message")).to match(/one line at a time/).and include('"x\ny"')
      expect(located_source(found)).to include("x\\n+y")
    end

    it "rejects visible text whose match depends on an artificial final line feed" do
      body = "rule(/x+\\n/, emit: :KEYWORD, priority: 1)\nrule(/x+/, emit: :IDENT)"
      found = diagnostic("textmate", body)

      expect(found).to include("code" => "FLEXR-E036", "message" => match(/line feed at the end of the document/))
      expect(found.fetch("message")).to include('"x\n"')
      expect(located_source(found)).to eq(body.lines.first.chomp)
    end

    it "continues a character run on the next line when no earlier rule can start inside it" do
      patterns = exported("textmate", "rule(/\\s+/, skip: true)\nrule(/[a-z]+/, emit: :IDENT)").dig("repository", "initial", "patterns")

      expect(patterns.first).to eq("match" => "[\\x{9}-\\x{D} ]+")
    end

    it "rejects an earlier rule that could start inside a character run on the next line" do
      found = diagnostic("textmate", "rule(/\\t+x/, emit: :TABBED)\nrule(/[ \\t\\n]+/, skip: true)\nrule(/[a-z]+/, emit: :IDENT)")

      expect(found.fetch("message")).to match(/next line/).and include('"\n\tx"')
      expect(located_source(found)).to eq("rule(/\\t+x/, emit: :TABBED)")
    end

    it "rejects a later rule that could match where a multiline rule starts" do
      body = <<~SPEC
        rule(/"[^"]*"/, emit: :STRING)
        rule('"', emit: :QUOTE)
      SPEC
      found = diagnostic("textmate", body)

      expect(found.fetch("message")).to match(/multiline rule/).and include('"\""')
      expect(located_source(found)).to eq(%(rule('"', emit: :QUOTE)))
    end

    it "reports a lexer class path that cannot name a scope" do
      path = write_file("paint.flexr.rb", "class Ünicode < Flexr::Lexer\n  rule('!', emit: :OPERATOR)\nend\n")
      err = StringIO.new
      status = Flexr::CLI.run(["export", path, "--to", "textmate", "--format", "json"], out: StringIO.new, err: err)

      expect(status).not_to eq(0)
      expect(JSON.parse(err.string).first).to include("code" => "FLEXR-E036", "message" => match(/ASCII constant path/))
    end

    it "rejects lexical state operations" do
      found = diagnostic("textmate", "rule('\"') { push :quoted; emit :DELIMITER }\nstate(:quoted) { rule('\"') { pop } }")

      expect(found.fetch("message")).to match(/state/)
      expect(located_source(found)).to include("push :quoted")
    end

    it "preserves an existing output when verification fails" do
      path = write_file("paint.tmLanguage.json", "existing\n")
      status, output, errors = export("textmate", numbers, "-o", path)

      expect(status).not_to eq(0)
      expect(output).to be_empty
      expect(errors).to include('"0.0"')
      expect(File.binread(path)).to eq("existing\n")
    end
  end

  describe "Monarch" do
    before { skip "Monarch export checks ECMAScript regexps with Node.js" unless node? }

    it "maps push, pop, and state switches to Monarch actions" do
      body = <<~SPEC
        rule(/[a-z]+/, emit: :IDENT)
        rule(/ +/, skip: true)
        rule('"') { push :quoted; emit :DELIMITER }
        rule("<") { push :angle; emit :DELIMITER }
        state(:quoted, inclusive: false) do
          rule(/[a-z]+/, emit: :CONTENTS)
          rule("!") { begin_state :loud; emit :OPERATOR }
          rule('"') { pop; emit :DELIMITER }
        end
        state(:loud, inclusive: false) { rule('"') { pop; emit :DELIMITER } }
        state(:angle, inclusive: false) { rule(">") { pop; emit :DELIMITER } }
      SPEC
      mapping = write_file("tokens.json", JSON.generate(tokens: { CONTENTS: "string" }))
      language = exported("monarch", body, "--token-map", mapping)

      expect(language).to include("unicode" => true, "includeLF" => true, "start" => "root")
      tokenizer = language.fetch("tokenizer")
      expect(tokenizer.keys).to eq(%w[root flexr_quoted flexr_loud flexr_angle])
      expect(tokenizer.fetch("root")).to eq([
        ["[a-z]+", "identifier"], [" +", ""],
        ['"', { "token" => "delimiter", "next" => "@flexr_quoted" }],
        ["<", { "token" => "delimiter", "next" => "@flexr_angle" }]
      ])
      expect(tokenizer.fetch("flexr_quoted")).to eq([
        ["[a-z]+", "string"],
        ["!", { "token" => "operator", "switchTo" => "@flexr_loud" }],
        ['"', { "token" => "delimiter", "next" => "@pop" }]
      ])
    end

    it "escapes characters that Monarch would expand inside a regexp" do
      language = exported("monarch", 'rule("$S1@x", emit: :OPERATOR)')

      source = language.dig("tokenizer", "root", 0, 0)
      expect(source).not_to include("$")
      expect(source).not_to include("@")
      expect(Regexp.new(source.gsub("\\x", "\\u00")).match("$S1@x").to_s).to eq("$S1@x")
    end

    it "moves a multiline string into a state that pops at its closing delimiter" do
      body = <<~'SPEC'
        rule(/"(?:\\.|[^"\\])*"/, emit: :STRING)
        rule(/[a-z]+/, emit: :IDENT)
        rule(/[ \n]/, skip: true)
      SPEC
      tokenizer = exported("monarch", body).fetch("tokenizer")

      expect(tokenizer.keys).to eq(%w[root flexr_multiline_0])
      expect(tokenizer.dig("root", 0)).to eq(['"', { "token" => "string", "next" => "@flexr_multiline_0" }])
      expect(tokenizer.fetch("flexr_multiline_0").first).to eq(['"', { "token" => "string", "next" => "@pop" }])
    end

    it "rejects state changes on whitespace runs that an editor would split at line boundaries" do
      body = <<~'SPEC'
        rule(/[ \n]+/) { push :space; emit :WHITESPACE }
        state(:space, inclusive: false) { rule("x", emit: :IDENT) }
      SPEC
      found = diagnostic("monarch", body)

      expect(found.fetch("message")).to include("cannot repeat a state operation")
      expect(located_source(found)).to include("push :space")
    end

    it "rejects a pop that can run in the root state" do
      found = diagnostic("monarch", "rule(/[a-z]+/, emit: :IDENT)\nrule(')') { pop; emit :DELIMITER }")

      expect(found.fetch("message")).to match(/pop.*root/)
      expect(located_source(found)).to include("pop")
    end

    it "rejects a state name that Monarch would resolve through a parent state" do
      found = diagnostic("monarch", "rule('\"') { push :\"in.string\"; emit :DELIMITER }\nstate(:\"in.string\") { rule('\"') { pop } }")

      expect(found.fetch("message")).to include("in.string")
    end

    it "rejects an action with more than one state operation" do
      body = "rule('(') { push :a; push :b; emit :DELIMITER }\nstate(:a) { rule(')') { pop } }\nstate(:b) { rule(']') { pop } }"
      found = diagnostic("monarch", body)

      expect(found.fetch("message")).to match(/one state operation/)
    end

    it "rejects a repetition whose body can match the empty string" do
      found = diagnostic("monarch", "rule(/x(?:ab|a?)*y/, emit: :IDENT)")

      expect(found.fetch("message")).to match(/repetition.*empty string/)
      expect(located_source(found)).to include("(?:ab|a?)*")
    end

    it "reports where ECMAScript and Onigmo would match different lengths" do
      check = Flexr::Export::EcmascriptCheck.new
      witness = check.first_difference([Flexr::Export::EcmascriptCheck::Pair.new(onigmo: "a|ab", ecmascript: "ab|a")], %w[x ab])

      expect(witness).to have_attributes(pair_index: 0, input: "ab", offset: 0, onigmo: 1, ecmascript: 2)
    end

    it "fails when Node.js is unavailable" do
      original = ENV.fetch("FLEXR_NODE", nil)
      ENV["FLEXR_NODE"] = File.join(@directory, "missing-node")
      status, output, errors = export("monarch", 'rule("!", emit: :OPERATOR)')

      expect(status).not_to eq(0)
      expect(output).to be_empty
      expect(errors).to include("Node.js")
    ensure
      original ? ENV["FLEXR_NODE"] = original : ENV.delete("FLEXR_NODE")
    end
  end
end
