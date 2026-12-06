# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"

RSpec.describe "portable specification subset" do
  around do |example|
    Dir.mktmpdir("flexr-portable-") do |directory|
      @directory = directory
      example.run
    end
  end

  def example_path(name)
    File.expand_path("../examples/#{name}/lexer.flexr.rb", __dir__)
  end

  def write_spec(body, preamble: "")
    @source = "raise 'the specification must not execute'\nclass Lexer < Flexr::Lexer\n#{preamble}#{body}\nend\n"
    path = File.join(@directory, "lexer.flexr.rb")
    File.binwrite(path, @source)
    path
  end

  def check(path, *options)
    out = StringIO.new
    err = StringIO.new
    status = Flexr::CLI.run(["check", path, "--portable", "--format", "json", *options], out: out, err: err)
    [status, JSON.parse(out.string.empty? ? "[]" : out.string), err.string]
  end

  def line_of(diagnostic)
    @source.byteslice(0, diagnostic.fetch("location").first).count("\n") + 1
  end

  it "accepts the JSON, TOML, GraphQL, and SQL examples with exact value plans" do
    %w[json toml graphql sql].each do |name|
      status, diagnostics, err = check(example_path(name))

      expect([name, status, diagnostics, err]).to eq([name, Flexr::CLI::EXIT_OK, [], ""])
    end
  end

  it "accepts table-based contexts, shortest states, channels, keywords, and declarative EOF" do
    path = write_spec(<<~'SPEC')
      keywords({ "end" => :END }, among: :WORD)
      state :short, match: :shortest do
        rule(/[a-z]+/, emit: :WORD)
        on_eof { emit :END, 42 }
      end
      rule(/#[^\n]*/, emit: :COMMENT, channel: :trivia)
      rule(/^a$/, emit: :LINE)
      rule(/\Az\z/, emit: :WHOLE)
      rule(/a/, followed_by: /b/, emit: :CONTEXT)
      rule(/x\R/, emit: :BREAK)
      rule(/(?<!b)x(?=c)/, emit: :GUARDED)
      rule(/[a-z]+/, emit: :WORD)
      on_eof { emit :EOF, nil }
    SPEC
    status, diagnostics, err = check(path)
    expect([status, err]).to eq([Flexr::CLI::EXIT_OK, ""])
    expect(diagnostics).not_to include(a_hash_including("code" => "FLEXR-E038"))
  end

  it "rejects arbitrary Ruby value computations without warning of omitted values" do
    path = write_spec("  rule(/a/) { emit :A, text.reverse }")
    status, diagnostics, err = check(path)

    expect([status, err]).to eq([Flexr::CLI::EXIT_FAILURE, ""])
    expect(diagnostics).to contain_exactly(a_hash_including("code" => "FLEXR-E038", "message" => a_string_including("value")))
  end

  it "reports opaque actions as errors and fails the check" do
    @source = File.binread(example_path("ruby_subset"))
    status, diagnostics, = check(example_path("ruby_subset"))

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    errors = diagnostics.select { |item| item.fetch("severity") == "error" }
    expect(errors.map { |item| [item.fetch("code"), line_of(item)] }).to eq([["FLEXR-E038", 13], ["FLEXR-E038", 14], ["FLEXR-E038", 19]])
    expect(errors.first.fetch("message")).to include("value expression")
  end

  it "accepts literal values, text values, priorities, and literal state operations" do
    path = write_spec(<<~SPEC)
      rule(/"/) { push :string }
      state :string do
        rule(/[^"]+/) { emit :CHARS, text }
        rule(/"/) do
          emit :QUOTE, nil
          pop
        end
      end
      rule(/true/, priority: 1) { emit :BOOL, true }
      rule(/[a-z]+/) { emit :WORD, "word" }
      rule(/[0-9]+/) { emit :INT, 42 }
      rule(/\\./) { begin_state :initial }
      rule(/ +/)
    SPEC

    expect(check(path)).to eq([Flexr::CLI::EXIT_OK, [], ""])
  end

  it "lists non-portable constructs at their source locations with reasons" do
    path = write_spec(<<~SPEC, preamble: "  option :allow_empty_match\n")
      rule(/(?<name>g)/) { emit :G, captures[:name] }
      rule(/h/) { emit :H, Integer(text) }
      rule(/i/) { more }
      on_eof { report_document }
      def next_token = super
    SPEC

    status, diagnostics, = check(path)

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    diagnostics = diagnostics.select { |item| item.fetch("code") == "FLEXR-E038" }
    messages = diagnostics.map { |item| [line_of(item), item.fetch("message")] }
    expect(messages).to include(
      [3, a_string_including("allow_empty_match")],
      [4, a_string_including("captures")],
      [5, a_string_including("value")],
      [6, a_string_including("opaque rule action")],
      [7, a_string_including("EOF action")],
      [8, a_string_including("overridden next_token")]
    )
    expect(diagnostics.map { |item| item.fetch("location").first }).to eq(diagnostics.map { |item| item.fetch("location").first }.sort)
  end

  it "rejects firstmatch backends at the backend declaration" do
    path = write_spec("  backend :firstmatch\n  rule(/a/, emit: :A)")
    status, diagnostics, = check(path)

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics.map { |item| [item.fetch("code"), line_of(item)] }).to eq([["FLEXR-E038", 3]])
    expect(diagnostics.first.fetch("message")).to include("firstmatch")
  end

  it "rejects firstmatch selected on the command line" do
    path = write_spec("  rule(/a/, emit: :A)")
    status, diagnostics, = check(path, "--backend", "firstmatch")

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics.first.fetch("message")).to include("firstmatch")
  end

  it "rejects non-UTF-8 specifications and runtime-only options" do
    path = write_spec(<<~SPEC)
      encoding Encoding::BINARY
      option :input_stack
      rule(/a/, emit: :A)
    SPEC

    status, diagnostics, = check(path)

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics.map { |item| item.fetch("message") }).to include(
      a_string_including("UTF-8"), a_string_including("input_stack")
    )
  end

  it "renders human output with source excerpts" do
    path = write_spec("  rule(/h/) { emit :H, Integer(text) }")
    out = StringIO.new
    status = Flexr::CLI.run(["check", path, "--portable", "--color", "never"], out: out, err: StringIO.new)

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(out.string).to include("error[FLEXR-E038]", "lexer.flexr.rb:3:24", "^")
  end

  it "keeps the default check unchanged" do
    path = write_spec("  rule(/h/) { emit :H, Integer(text) }")

    expect(Flexr::CLI.run(["check", path], out: StringIO.new, err: StringIO.new)).to eq(Flexr::CLI::EXIT_OK)
  end
end
