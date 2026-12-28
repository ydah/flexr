# frozen_string_literal: true

require "json"
require "open3"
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
    File.expand_path("../examples/#{name}/lexer.flexr", __dir__)
  end

  def write_spec(body, preamble: "", footer: "")
    @source = "#{preamble}%%\n#{body}\n%%\nraise 'the specification must not execute'\nclass Lexer < Flexr::Lexer\n#{footer}end\n"
    path = File.join(@directory, "lexer.flexr")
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

  it "accepts the portable examples with exact value plans" do
    %w[json toml graphql sql calculator toy_lang with_lrama with_racc].each do |name|
      status, diagnostics, err = check(example_path(name))

      expect([name, status, diagnostics, err]).to eq([name, Flexr::CLI::EXIT_OK, [], ""])
    end
  end

  it "checks and generates portable actions without loading a Ruby parser" do
    path = write_spec(<<~SPEC, preamble: "%x body\n")
      a        self.push_state("body"); emit(:A, text.upcase)
      <body>b  emit :B, "a;b"; pop_state()
      c        self.state = :body; skip
      <<EOF>>  emit :DONE, false
    SPEC
    script = <<~RUBY
      require "flexr/cli"
      path, output = ARGV
      abort unless Flexr::CLI.run(["check", path, "--portable"]).zero?
      abort unless Flexr::CLI.run(["generate", path, "--target", "js", "-o", output]).zero?
      abort "parser loaded" if defined?(Ripper) || defined?(Prism) || defined?(Parser)
    RUBY
    output, status = Open3.capture2e({ "RUBYOPT" => nil }, RbConfig.ruby, "--disable-gems", "-Ilib", "-e", script,
                                     path, File.join(@directory, "lexer.mjs"))
    expect(status).to be_success, output
  end

  it "accepts table-based contexts, shortest states, channels, keywords, and declarative EOF" do
    path = write_spec(<<~'SPEC', preamble: "%x short\n%shortest short\n%keywords WORD \"end\"\n")
      <short>[a-z]+   emit :WORD
      <short><<EOF>>  emit :END, 42
      "#"[^\n]*      [channel: :trivia] emit :COMMENT
      ^a$             emit :LINE
      \Az\z           emit :WHOLE
      a/b             emit :CONTEXT
      x\R             emit :BREAK
      (?<!b)x(?=c)    emit :GUARDED
      [a-z]+          emit :WORD
      <<EOF>>         emit :EOF, nil
    SPEC
    status, diagnostics, err = check(path)
    expect([status, err]).to eq([Flexr::CLI::EXIT_OK, ""])
    expect(diagnostics).not_to include(a_hash_including("code" => "FLEXR-E038"))
  end

  it "rejects arbitrary Ruby value computations without warning of omitted values" do
    path = write_spec("a  emit :A, text.reverse")
    status, diagnostics, err = check(path)

    expect([status, err]).to eq([Flexr::CLI::EXIT_FAILURE, ""])
    expect(diagnostics).to contain_exactly(a_hash_including("code" => "FLEXR-E038", "message" => a_string_including("value")))
  end

  it "reports opaque actions as errors and fails the check" do
    @source = File.binread(example_path("ruby_subset"))
    status, diagnostics, = check(example_path("ruby_subset"))

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    errors = diagnostics.select { |item| item.fetch("severity") == "error" }
    expect(errors.map { |item| [item.fetch("code"), line_of(item)] }).to eq([["FLEXR-E038", 7]])
    expect(errors.first.fetch("message")).to include("value expression")
  end

  it "accepts literal values, text values, priorities, and literal state operations" do
    path = write_spec(<<~'SPEC', preamble: "%x string\n")
      \"             push :string
      <string>[^"]+  emit :CHARS, text
      <string>\"     emit :QUOTE, nil; pop
      true           [priority: 1] emit :BOOL, true
      [a-z]+         emit :WORD, "word"
      [0-9]+         emit :INT, 42
      \.             begin_state :initial
      [ ]+           emit nil
    SPEC

    expect(check(path)).to eq([Flexr::CLI::EXIT_OK, [], ""])
  end

  it "rejects executable expressions, interpolation and blocks without running them" do
    path = write_spec(<<~'SPEC')
      a  emit :A, "#{raise 'interpolation'}"
      b  other.emit :B
      c  emit(:C) { raise 'block' }
      d  emit :D, text.byteslice(1, dangerous)
      e  emit :E if false
    SPEC

    status, diagnostics, = check(path)
    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics.select { |item| item["code"] == "FLEXR-E038" }.map { |item| line_of(item) }).to eq([2, 3, 4, 5, 6])
  end

  it "requires complete calls, including the end of every value expression" do
    path = write_spec(<<~'SPEC')
      a  emit :A, text.upcase.reverse
      b  emit :B, "#@secret"
      c  emit :C, text.byteslice(1..3) + "x"
      d  emit :D, 12 * 3
      e  emit :E, "a;b"; unknown
      f  emit(:F
      g  emit :G, text.byteslice(1, 2, 3)
      h  pop_state(1)
      i  emit :I, :42
      j  emit :J, text.to_i(36)
      k  emit :K, text.to_i + 1
      l  emit :L, text[/x/]
      m  emit :M, text.to_sym[0]
      n  emit :N, text.upcase.byteslice(0, 1)
      o  emit :O, text.upcase.reverse
    SPEC
    status, diagnostics, = check(path)
    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics.select { |item| item["code"] == "FLEXR-E038" }.map { |item| line_of(item) }).to eq((2..16).to_a)
  end

  it "lists non-portable constructs at their source locations with reasons" do
    path = write_spec(<<~SPEC, preamble: "%option allow_empty_match\n", footer: "  def next_token = super\n")
      (?<name>g)  emit :G, captures[:name]
      h           emit :H, Integer(text)
      i           more
      <<EOF>>     report_document
    SPEC

    status, diagnostics, = check(path)

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    diagnostics = diagnostics.select { |item| item.fetch("code") == "FLEXR-E038" }
    messages = diagnostics.map { |item| [line_of(item), item.fetch("message")] }
    expect(messages).to include(
      [1, a_string_including("allow_empty_match")],
      [3, a_string_including("captures")],
      [4, a_string_including("value")],
      [5, a_string_including("opaque rule action")],
      [6, a_string_including("EOF action")],
      [11, a_string_including("overridden next_token")]
    )
    expect(diagnostics.map { |item| item.fetch("location").first }).to eq(diagnostics.map { |item| item.fetch("location").first }.sort)
  end

  it "accepts rules for words that are also names of runtime methods" do
    path = write_spec(<<~SPEC)
      "delegate"    emit :DELEGATE
      "scan_until"  emit :SCAN
      "push_input"  skip
      [a-z_]+       emit :WORD
    SPEC

    expect(check(path)).to eq([Flexr::CLI::EXIT_OK, [], ""])
  end

  it "accepts emitted values that contain the names of runtime methods" do
    path = write_spec(%(a  emit :A, "delegate"\nb  emit :B, :push_input\nc  { emit :C, 'scan_until' }\nd  emit :D, "reject!"))

    expect(check(path)).to eq([Flexr::CLI::EXIT_OK, [], ""])
    # The method call after the value still counts.
    status, diagnostics, = check(write_spec(%(a  { emit :A, "x"; delegate(Other, capture: :b) })))
    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics).to include(a_hash_including("message" => a_string_including("delegation")))
  end

  it "rejects rules and methods whose behavior a portable target would silently lose" do
    {
      "a  [after_token: :B] emit :A" => "previous-token filters",
      "a  emit :A; push :missing" => "undefined state :missing",
      "a  { delegate(Other); skip }" => "delegation",
      "a  { scan_until(\"x\"); skip }" => "dynamic_delimiters",
      "a  emit :A, text[0..9007199254740992]" => "token value expression",
      "a  emit :A, text[0, 9007199254740992]" => "token value expression",
      'a  emit :A, text.delete("a-z")' => "token value expression",
      'a  emit :A, text.gsub("a", "\\\\0")' => "token value expression",
      'a  emit :A, text.gsub("", "-")' => "token value expression",
      "a  { emit :A, text.gsub(/a/, '') }" => "token value expression"
    }.each do |rule, reason|
      status, diagnostics, = check(write_spec("#{rule}\nb  emit :B"))
      errors = diagnostics.select { |item| item.fetch("code") == "FLEXR-E038" }

      expect(status).to eq(Flexr::CLI::EXIT_FAILURE), rule
      expect(errors).to include(a_hash_including("message" => a_string_including(reason))), rule
    end
    helper = write_spec("a  emit :A", footer: "  def helper = push_input(\"b\")\n")
    expect(check(helper)[1]).to contain_exactly(a_hash_including("message" => a_string_including("input_stack")))
  end

  it "rejects firstmatch backends at the backend declaration" do
    path = write_spec("a  emit :A", preamble: "%backend firstmatch\n")
    status, diagnostics, = check(path)

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics.map { |item| [item.fetch("code"), line_of(item)] }).to eq([["FLEXR-E038", 1]])
    expect(diagnostics.first.fetch("message")).to include("firstmatch")
  end

  it "rejects firstmatch selected on the command line" do
    path = write_spec("a  emit :A")
    status, diagnostics, = check(path, "--backend", "firstmatch")

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics.first.fetch("message")).to include("firstmatch")
  end

  it "rejects non-UTF-8 specifications and runtime-only options" do
    path = write_spec("a  emit :A", preamble: "%encoding BINARY\n%option input_stack\n")

    status, diagnostics, = check(path)

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(diagnostics.map { |item| item.fetch("message") }).to include(
      a_string_including("UTF-8"), a_string_including("input_stack")
    )
  end

  it "renders human output with source excerpts" do
    path = write_spec("h  emit :H, Integer(text)")
    out = StringIO.new
    status = Flexr::CLI.run(["check", path, "--portable", "--color", "never"], out: out, err: StringIO.new)

    expect(status).to eq(Flexr::CLI::EXIT_FAILURE)
    expect(out.string).to include("error[FLEXR-E038]", "lexer.flexr:2:1", "^")
  end

  it "keeps the default check unchanged" do
    path = write_spec("h  emit :H, Integer(text)")

    expect(Flexr::CLI.run(["check", path], out: StringIO.new, err: StringIO.new)).to eq(Flexr::CLI::EXIT_OK)
  end
end
