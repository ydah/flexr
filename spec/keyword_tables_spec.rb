# frozen_string_literal: true

require "open3"
require "stringio"

RSpec.describe "keyword tables" do
  let(:source) do
    <<~'RUBY'
      %emits SCOPE
      %keywords IDENT "if" "else" "élève"
      %keywords IDENT "yes" => :TRUE "true" => :TRUE
      %%
      \s+  skip
      [[:alpha:]_][[:alnum:]_]*  emit :IDENT
      "::"  emit :SCOPE
      %%
      class KeywordLexer < Flexr::Lexer
      end
    RUBY
  end

  def with_spec(code = source)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.binwrite(path, code)
      yield path, directory
    end
  end

  def run_cli(*argv)
    out = StringIO.new
    err = StringIO.new
    [Flexr::CLI.run(argv, out: out, err: err), out.string, err.string]
  end

  def standalone_tokens(path, directory, input)
    lexer = File.join(directory, "standalone.rb")
    File.binwrite(lexer, Flexr::Generator.new(path, options: { standalone: true }).generate)
    runner = File.join(directory, "run.rb")
    File.binwrite(runner, "require_relative 'standalone'\nputs JSON.generate(KeywordLexer.new(ARGV.fetch(0)).tokens)\n")
    out, err, result = Open3.capture3(RbConfig.ruby, "--disable-gems", runner, input)
    expect(result).to be_success, err
    JSON.parse(out)
  end

  it "remaps exact accepted lexemes and preserves their values across execution modes" do
    input = "if ifx else élève :: yes true"
    expected = [[:IF, "if"], [:IDENT, "ifx"], [:ELSE, "else"], [:ÉLÈVE, "élève"], [:SCOPE, "::"],
                [:TRUE, "yes"], [:TRUE, "true"]]

    with_spec do |path, directory|
      scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source(path))
      expect(scope::KeywordLexer.new(StringIO.new(input), chunk_size: 1).tokens).to eq(expected)
      generated = Flexr::Source.load_ruby(Flexr::Generator.new(path).generate)
      expect(generated::KeywordLexer.new(input).tokens).to eq(expected)

      expect(standalone_tokens(path, directory, input)).to eq(expected.map { |type, value| [type.to_s, value] })
    end
  end

  it "uses only the winning rule's lexeme during more and leaves the emitted value intact" do
    code = <<~RUBY
      %token_kind struct
      %keywords IDENT "if"
      %%
      ":"  more
      [a-z]+  emit :IDENT
      %%
      class KeywordLexer < Flexr::Lexer
      end
    RUBY
    with_spec(code) do |path, _directory|
      [Flexr::Source.ruby_source(path), Flexr::Generator.new(path).generate].each do |ruby|
        scope = Flexr::Source.load_ruby(ruby)
        token = scope::KeywordLexer.new(":if").next_token
        expect([token.type, token.value]).to eq([:IF, ":if"])
        expect(token.location.byte_end).to eq(3)
      end
    end
  end

  it "shows keyword mappings in DOT and explain and the mapped token in input trace" do
    with_spec do |path, _directory|
      %w[dot explain trace].each do |command|
        status, out, err = run_cli(command, path)
        expect(status).to eq(0), err
        expect(out).to include("keywords among :IDENT", "=> :IF")
      end
      [[], ["--generated"]].each do |options|
        status, out, err = run_cli("trace", path, "--input", "if", "--format", "json", *options)
        expect(status).to eq(0), err
        expect(JSON.parse(out).fetch("steps").first.fetch("token")).to eq('[:IF, "if"]')
      end
    end
  end

  it "keeps keywords out of the DFA and preserves custom actions and competing rules" do
    lexer = Class.new(Flexr::Lexer) do
      rule("else", emit: :SPECIAL)
      rule("custom") { emit :IDENT, :custom_value }
      rule(/[a-z]+/, emit: :IDENT)
      keywords %w[if else custom], among: :IDENT
      rule(/\s+/, skip: true)
    end
    expect(lexer.new("if else custom ifx").tokens).to eq(
      [[:IF, "if"], [:SPECIAL, "else"], %i[IDENT custom_value], [:IDENT, "ifx"]]
    )

    plain = Class.new(Flexr::Lexer) { rule(/[a-z]+/, emit: :IDENT) }
    classified = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      keywords %w[if else], among: :IDENT
    end
    expect(classified.compile!.stats).to eq(plain.compile!.stats)
  end

  it "does not inherit keyword remapping when a subclass declares its own rules" do
    parent = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      keywords %w[if], among: :IDENT
    end
    expect(parent.new("if").tokens).to eq([[:IF, "if"]])
    child = Class.new(parent) { rule(/[a-z]+/, emit: :IDENT) }
    expect(child.new("if").tokens).to eq([[:IDENT, "if"]])
  end

  it "supports computed keyword tables in the runtime DSL" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      keywords %w[if else].reverse, among: :IDENT
    end
    expect(lexer.new("if").tokens).to eq([[:IF, "if"]])
  end

  it "matches a named pattern before remapping keywords in runtime and static generation" do
    code = <<~'RUBY'
      %keywords IDENT "if" "end"
      %emits RESERVED
      NAME (?!reserved)[a-z]+
      %%
      \s+  skip
      "reserved"  emit :RESERVED
      {NAME}  emit :IDENT
      %%
      class KeywordLexer < Flexr::Lexer
      end
    RUBY
    input = "if ifx reserved end"
    expected = [[:IF, "if"], [:IDENT, "ifx"], [:RESERVED, "reserved"], [:END, "end"]]
    with_spec(code) do |path, directory|
      [Flexr::Source.ruby_source(path), Flexr::Generator.new(path).generate].each do |ruby|
        scope = Flexr::Source.load_ruby(ruby)
        expect(scope::KeywordLexer.new(input).tokens).to eq(expected)
      end
      expect(standalone_tokens(path, directory, input)).to eq(expected.map { |type, value| [type.to_s, value] })
      status, out, err = run_cli("check", path, "--format", "json")
      expect(status).to eq(0), err
      expect(JSON.parse(out)).to be_empty
    end
    with_spec(code.sub('"end"', '"reserved"')) do |path, _directory|
      status, _out, err = run_cli("check", path, "--format", "json")
      expect(status).to eq(1)
      expect(JSON.parse(err).first).to include("code" => "FLEXR-E028", "note" => 'input "reserved"',
                                                "help" => a_string_ending_with("such as emit :IDENT, text, does not count"))
    end
  end

  it "declares the base and mapped types once for tokens and grammar validation" do
    with_spec(source.sub(' "élève"', "")) do |path, directory|
      grammar = File.join(directory, "parser.y")
      File.binwrite(grammar, "%token IDENT IF ELSE TRUE SCOPE\n%%\n")
      status, out, err = run_cli("tokens", path, "--format", "lrama")
      expect(status).to eq(0), err
      expect(out).to eq("%token SCOPE IDENT IF ELSE TRUE\n")
      status, out, err = run_cli("check", path, "--grammar", grammar, "--format", "json")
      expect(status).to eq(0), err
      expect(JSON.parse(out)).to be_empty
    end
  end

  it "rejects a keyword that only partially matches the target rule and reports its declaration" do
    code = <<~RUBY
      %keywords IDENT "if!"
      %%
      [a-z]+  emit :IDENT
      %%
      class KeywordLexer < Flexr::Lexer
      end
    RUBY
    with_spec(code) do |path, _directory|
      status, _out, err = run_cli("check", path, "--format", "json")
      expect(status).to eq(1)
      diagnostic = JSON.parse(err).fetch(0)
      expect(diagnostic.fetch("code")).to eq("FLEXR-E028")
      expect(diagnostic.fetch("note")).to include("if!")
      expect(code.byteslice(diagnostic.fetch("location").first, 9)).to eq("%keywords")
    end
  end

  it "rejects a different type for an existing spelling and accepts aliases of one type" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      keywords({ "true" => :YES, "yes" => :YES }, among: :IDENT)
    end
    expect { lexer.keywords(%w[true], among: :IDENT) }.to raise_error(Flexr::CompileError, /true/)
    expect(lexer.new("yes").tokens).to eq([[:YES, "yes"]])
  end

  it "reports a keyword covered by an earlier literal rule" do
    code = <<~RUBY
      %keywords IDENT "if"
      %emits SPECIAL
      %%
      "if"  emit :SPECIAL
      [a-z]+  emit :IDENT
      %%
      class KeywordLexer < Flexr::Lexer
      end
    RUBY
    with_spec(code) do |path, _directory|
      status, out, err = run_cli("check", path, "--format", "json")
      expect(status).to eq(0), err
      expect(JSON.parse(out)).to include(hash_including("code" => "FLEXR-W022", "note" => /"if"/))
    end
  end

  it "reports shadowed keywords using priority before source order" do
    lexer = Class.new(Flexr::Lexer) do
      rule("if", emit: :SPECIAL)
      rule(/[a-z]+/, emit: :IDENT, priority: 1)
      rule("else", emit: :SPECIAL, priority: 2)
      keywords %w[if else], among: :IDENT
    end
    expect(lexer.new("if").tokens).to eq([[:IF, "if"]])
    expect(lexer.new("else").tokens).to eq([[:SPECIAL, "else"]])

    warnings = lexer.compile!.diagnostics.select { |diagnostic| diagnostic.code == "FLEXR-W022" }
    expect(warnings.map(&:note)).to contain_exactly(a_string_including('"else"'))
  end

  it "suggests grouping only when literal and identifier priorities agree" do
    code = <<~RUBY
      %%
      "if"  [priority: 1] emit :IF
      "else"  [priority: 1] emit :ELSE
      [a-z]+  [priority: 1] emit :IDENT
      %%
      class KeywordLexer < Flexr::Lexer
      end
    RUBY
    with_spec(code) do |path, _directory|
      _status, out, _err = run_cli("check", path, "--format", "json")
      expect(JSON.parse(out)).to include(hash_including("code" => "FLEXR-I003"))
    end
    different = code.sub("[priority: 1] emit :IDENT", "[priority: 0] emit :IDENT")
    with_spec(different) do |path, _directory|
      _status, out, _err = run_cli("check", path, "--format", "json")
      expect(JSON.parse(out)).not_to include(hash_including("code" => "FLEXR-I003"))
    end
  end

  {
    "covers each literal" => ["", "[a-z]+  emit :IDENT", ["FLEXR-I003"]],
    "needs trailing context" => ["", "[a-z]+/;  emit :IDENT", []],
    "matches only at the start of a line" => ["", "^[a-z]+  emit :IDENT", []],
    "matches only at the end of a line" => ["", "[a-z]+$  emit :IDENT", []],
    "is on another channel" => ["", "[a-z]+  [channel: :names] emit :IDENT", []],
    "is skipped" => ["", "[a-z]+  skip", []],
    "covers one of the literals" => ["", "i[a-z]*  emit :IDENT", []],
    "shares its token with another rule" => ["", "[a-z]+  emit :IDENT\n[0-9]+  emit :IDENT", []],
    "has a keyword table" => ["%keywords IDENT \"while\"", "[a-z]+  emit :IDENT", []]
  }.each do |condition, (declaration, rule, expected)|
    it "suggests grouping #{expected.empty? ? 'nothing' : 'literals'} when the identifier rule #{condition}" do
      code = "#{declaration}\n%%\n\"if\"  emit :IF\n\"else\"  emit :ELSE\n#{rule}\n%%\nclass KeywordLexer < Flexr::Lexer\nend\n"
      with_spec(code) do |path, _directory|
        status, out, err = run_cli("check", path, "--format", "json")
        expect(status).to eq(0), err
        expect(JSON.parse(out).map { |item| item.fetch("code") } & ["FLEXR-I003"]).to eq(expected)
      end
    end
  end

  {
    "needs trailing context" => ["\"if\"/;  emit :SPECIAL", "[a-z]+  emit :IDENT"],
    "matches only at the start of a line" => ["^if  emit :SPECIAL", "[a-z]+  emit :IDENT"],
    "matches only at the end of a line" => ["if$  emit :SPECIAL", "[a-z]+  emit :IDENT"],
    "is missing from one of the states" => ["\"if\"  emit :SPECIAL", "<*>[a-z]+  emit :IDENT"],
    "is shorter than the identifier with its trailing context" => ["\"if\"  emit :SPECIAL", "[a-z]+/;  emit :IDENT"]
  }.each do |condition, rules|
    it "does not report a keyword when the competing rule #{condition}" do
      code = "%x other\n%keywords IDENT \"if\"\n%%\n#{rules.join("\n")}\n%%\nclass KeywordLexer < Flexr::Lexer\nend\n"
      with_spec(code) do |path, _directory|
        status, out, err = run_cli("check", path, "--format", "json")
        expect(status).to eq(0), err
        expect(JSON.parse(out)).not_to include(hash_including("code" => "FLEXR-W022"))
      end
    end
  end

  it "suggests grouping consecutive literal rules covered by the same identifier" do
    code = <<~RUBY
      %%
      "if"  emit :IF
      "else"  emit :ELSE
      [a-z]+  emit :IDENT
      %%
      class KeywordLexer < Flexr::Lexer
      end
    RUBY
    with_spec(code) do |path, _directory|
      status, out, err = run_cli("check", path, "--format", "json", "--warn-as-error")
      expect(status).to eq(0), err
      expect(JSON.parse(out)).to include(hash_including("code" => "FLEXR-I003", "help" => /keywords.*IDENT/))
      _status, silenced, _err = run_cli("check", path, "--format", "json", "--warn", "none")
      expect(JSON.parse(silenced)).not_to include(hash_including("code" => "FLEXR-I003"))
    end
    with_spec(code.sub("[a-z]+", "other  emit :OTHER\n[a-z]+")) do |path, _directory|
      _status, out, _err = run_cli("check", path, "--format", "json")
      expect(JSON.parse(out)).not_to include(hash_including("code" => "FLEXR-I003"))
    end
    with_spec("%keywords IF \"if\" => :SPECIAL\n#{code}") do |path, _directory|
      _status, out, _err = run_cli("check", path, "--format", "json")
      expect(JSON.parse(out)).not_to include(hash_including("code" => "FLEXR-I003"))
    end
  end
end
