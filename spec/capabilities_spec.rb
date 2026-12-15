# frozen_string_literal: true

require "json"
require "stringio"

RSpec.describe "lexer capabilities" do
  expected = {
    "calculator" => %w[longest opaque_actions],
    "graphql" => %w[longest],
    "json" => %w[longest opaque_actions],
    "ruby_subset" => %w[longest opaque_actions],
    "sql" => %w[longest opaque_actions],
    "toml" => %w[longest],
    "toy_lang" => %w[longest opaque_actions],
    "with_lrama" => %w[longest],
    "with_racc" => %w[longest]
  }.freeze

  expected.each do |example, names|
    it "identifies the #{example} example in stats and the generated header" do
      path = File.expand_path("../examples/#{example}/lexer.flexr", __dir__)
      expect(JSON.parse(run_cli("stats", path)).fetch("capabilities")).to eq(names)
      expect(Flexr::Generator.new(path).generate).to include("# capabilities: #{names.join(',')}\n")
    end
  end

  it "identifies the regexp tokenizer used by the golden check" do
    path = File.expand_path("../lib/flexr/regexp/tokenizer.flexr", __dir__)
    expect(JSON.parse(run_cli("stats", path)).fetch("capabilities")).to eq(%w[longest opaque_actions])
  end

  it "reports rule and action evidence with optimizer restrictions" do
    with_spec(<<~'RUBY') do |path|
      %backend direct
      %emits WORD
      %keywords WORD "if"
      %%
      ^z$  [channel: :comment, priority: 2] emit :comment
      (?<head>a)b/"c"  emit :CAPTURE, captures[:head]
      (?<=a)\bb(?=c)  emit :CONTEXT
      [a-z]+  emit :WORD
      "!"  more; push_input(input); scan_until("!"); delegate(OtherLexer); emit :MISC
      <<EOF>>  emit :EOF
      %%
      class CapabilityLexer < Flexr::Lexer
      end
    RUBY
      report = run_cli("explain", path, "--capabilities")
      expect(report).to match(/^channels\s+#{Regexp.escape(path)}:5\b/)
      expect(report).to match(/^more_less\s+#{Regexp.escape(path)}:9\b/)
      expect(report).to include("incremental reuse needs `pure_actions: true`", "parallel_tokens scans serially")
      expect(JSON.parse(run_cli("stats", path)).fetch("capabilities")).to eq(%w[
        captures channels delegation delimiters end_anchors eof_actions input_stack keywords longest lookahead
        lookbehind more_less opaque_actions priority start_anchors tagged_captures trailing_context word_boundary
      ])
    end
  end

  it "recognizes declared features and EOF effects without counting quoted action text" do
    with_spec(<<~RULES) do |path|
      %option input_stack delegation dynamic_delimiters
      %%
      x  emit :X, "more"
      <<EOF>>  self.less(0)
      %%
      class CapabilityLexer < Flexr::Lexer
      end
    RULES
      report = JSON.parse(run_cli("stats", path))
      expect(report.fetch("capabilities")).to eq(%w[delegation delimiters eof_actions input_stack longest more_less opaque_actions])
      explanation = run_cli("explain", path, "--capabilities")
      expect(explanation.lines.grep(/^more_less\s/).length).to eq(1)
    end
  end

  it "uses the selected backend and recognizes genuinely unescaped assertions" do
    with_spec(<<~'RUBY') do |path|
      %%
      \\b|[\b^$]  emit :LITERAL
      (?<part>a)\z  emit :WORD
      %%
      class CapabilityLexer < Flexr::Lexer
      end
    RUBY
      report = JSON.parse(run_cli("stats", path, "--backend", "firstmatch"))
      expect(report.fetch("capabilities")).to eq(%w[captures end_anchors firstmatch])
    end
  end

  it "preserves the stats for a lexical state named capabilities" do
    with_spec(<<~RUBY) do |path|
      %x capabilities
      %%
      "a"  emit :WORD
      <capabilities>"b"  emit :WORD
      %%
      class CapabilityLexer < Flexr::Lexer
      end
    RUBY
      report = JSON.parse(run_cli("stats", path))
      expect(report.fetch("capabilities")).to eq(%w[longest])
      expect(report.fetch("states").keys).to contain_exactly("initial", "capabilities")
    end
  end

  it "reports parser contexts when generation uses a grammar" do
    begin
      require "lrama"
    rescue LoadError
      skip "Lrama is needed to build parser-state fixtures"
    end

    with_spec(<<~RUBY) do |path|
      %%
      "a"  emit :WORD
      %%
      class CapabilityLexer < Flexr::Lexer
      end
    RUBY
      grammar = File.join(File.dirname(path), "parser.y")
      File.write(grammar, "%token WORD\n%%\ninput: WORD ;\n%%\n")
      expect(JSON.parse(run_cli("stats", path, "--lrama-grammar", grammar)).fetch("capabilities")).to eq(%w[longest parser_contexts])
      expect(Flexr::Generator.new(path, options: { lrama_grammar: grammar }).generate).to include(
        "# capabilities: longest,parser_contexts\n"
      )
    end
  end

  def run_cli(*arguments)
    output = StringIO.new
    errors = StringIO.new
    expect(Flexr::CLI.run(arguments, out: output, err: errors)).to eq(0), errors.string
    output.string
  end

  def with_spec(source)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, source)
      yield path
    end
  end
end
