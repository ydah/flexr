# frozen_string_literal: true

require "json"
require "stringio"

RSpec.describe "CLI parser grammar and signature options" do
  let(:grammar) do
    <<~GRAMMAR
      class CliParser
        token PREFIX OTHER LEFT RIGHT LONG
      rule
        input : PREFIX LEFT | PREFIX RIGHT | OTHER LONG
      end
    GRAMMAR
  end

  let(:rules) do
    <<~LEXER
      rule("p", emit: :PREFIX)
      rule("o", emit: :OTHER)
      rule("a", emit: :LEFT)
      rule("a", emit: :RIGHT, priority: 1)
      rule("z", emit: :LONG)
    LEXER
  end

  def run_cli(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(arguments, out: output, err: errors)
    [status, output.string, errors.string]
  end

  def with_sources
    Dir.mktmpdir("flexr-parser-grammar-cli-") do |directory|
      grammar_path = File.join(directory, "parser.y")
      spec_path = File.join(directory, "lexer.flexr.rb")
      File.write(grammar_path, grammar)
      File.write(spec_path, "require \"flexr\"\nclass CliLexer < Flexr::Lexer\n#{rules}\nend\n")
      yield spec_path, grammar_path, directory
    end
  end

  it "generates Racc parser-state contexts" do
    with_sources do |spec, grammar, directory|
      output = File.join(directory, "lexer.rb")
      status, _out, errors = run_cli("generate", spec, "--racc-grammar", grammar, "-o", output)

      expect(status).to eq(0), errors
      expect(File.read(output)).to include("Flexr::Runtime::ParserContexts.install(self, ")
    end
  end

  it "reports Racc states that accept tied terminals" do
    with_sources do |spec, grammar, _directory|
      status, out, errors = run_cli("check", spec, "--racc-grammar", grammar, "--format", "json")

      expect(status).to eq(0), errors
      ambiguity = JSON.parse(out).select { |item| item.fetch("code") == "FLEXR-W024" }
      expect(ambiguity).to contain_exactly(include(
        "message" => /accepts both :LEFT and :RIGHT/,
        "help" => "parser path: PREFIX •"
      ))
    end
  end

  it "writes a signature next to the generated lexer" do
    with_sources do |spec, _grammar, directory|
      output = File.join(directory, "lexer.rb")
      signature = File.join(directory, "sig", "lexer.rbs")
      Dir.mkdir(File.dirname(signature))
      status, _out, errors = run_cli("generate", spec, "-o", output, "--rbs", signature)

      expect(status).to eq(0), errors
      expect(File.read(signature)).to include("type token_type = :PREFIX | :OTHER | :LEFT | :RIGHT | :LONG\n")
    end
  end

  [
    [%w[stats --racc-grammar parser.y], /--racc-grammar is only valid for generation or check/],
    [%w[check --rbs lexer.rbs], /--rbs is only valid for generation/],
    [%w[check --racc-grammar parser.y --eval], /--racc-grammar requires static check; remove --eval/],
    [%w[generate --racc-grammar parser.y --lrama-grammar parser.y], /choose one parser grammar/],
    [%w[generate --rbs lexer.rbs --eval], /--rbs requires static generation/]
  ].each do |(command, *options), message|
    it "rejects #{([command] + options).join(' ')}" do
      with_sources do |spec, _grammar, directory|
        arguments = options.map { |option| option.include?(".") ? File.join(directory, option) : option }
        status, _out, errors = run_cli(command, spec, *arguments)

        expect(status).to eq(2)
        expect(errors).to match(message)
      end
    end
  end

  it "documents both options in help" do
    _status, out, _errors = run_cli("--help")

    expect(out).to include("--racc-grammar PATH", "--rbs PATH")
  end
end
