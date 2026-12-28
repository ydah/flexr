# frozen_string_literal: true

require "stringio"

RSpec.describe Flexr::DiagnosticSet do
  let(:source) { "class Lexer < Flexr::Lexer\n  rule(/if/) { emit :IF }\nend\n" }
  let(:location) { [source.index("rule"), source.index("\nend")] }
  let(:diagnostic) do
    Flexr::Diagnostics.warning("FLEXR-W001", "rule is unreachable", location: location,
                               help: "reorder the rules", note: "an earlier rule wins")
  end
  let(:set) { described_class.new << diagnostic }

  it "renders source coordinates and a caret range before help and notes" do
    expect(set.render(color: :never, source: source, path: "lexer.flexr")).to eq(<<~TEXT.chomp)
      warning[FLEXR-W001]: rule is unreachable
        --> lexer.flexr:2:3
        |
      2 |   rule(/if/) { emit :IF }
        |   ^^^^^^^^^^^^^^^^^^^^^^^
        help: reorder the rules
        note: an earlier rule wins
    TEXT
  end

  it "keeps rendering without source context backward compatible" do
    expect(set.render(color: :never)).to eq(<<~TEXT.chomp)
      warning[FLEXR-W001]: rule is unreachable
        help: reorder the rules
        note: an earlier rule wins
    TEXT
  end

  it "keeps JSON locations as byte ranges without embedding source context" do
    expect(JSON.parse(set.render(format: :json, source: source, path: "lexer.flexr")))
      .to eq([JSON.parse(JSON.generate(diagnostic.to_h))])
  end

  it "underlines wide and combining characters by their width in a terminal" do
    text = "\"コード・ｶﾞ\" rule(/日e\u0301😀/)\n"
    offset = text.b.index("rule")
    diagnostic.location = [offset, text.bytesize - 1]

    expect(set.render(color: :never, source: text, path: "wide.flexr").lines).to include(
      "  --> wide.flexr:1:10\n", "  | #{' ' * 13}#{'^' * 13}\n"
    )
  end

  it "counts UTF-8 characters rather than bytes and preserves indentation tabs" do
    text = "# é\n\té = 1; rule(/é/)\n"
    offset = text.b.index("rule")
    diagnostic.location = [offset, text.bytesize - 1]

    expect(set.render(color: :never, source: text, path: "utf8.flexr")).to include(
      "  --> utf8.flexr:2:9\n",
      "2 | \té = 1; rule(/é/)\n",
      "  | \t       ^^^^^^^^^"
    )
  end

  it "shows only the first source line of a multiline range and strips CRLF" do
    text = "#{"\r\n" * 9}  rule(/if/) do\r\n    emit :IF\r\n  end\r\n"
    diagnostic.location = [text.index("rule"), text.bytesize]

    rendered = set.render(color: :never, source: text, path: "multiline.flexr")

    expect(rendered).to include(<<~TEXT.chomp)
        --> multiline.flexr:10:3
         |
      10 |   rule(/if/) do
         |   ^^^^^^^^^^^^^
    TEXT
    expect(rendered).not_to include("\r", "emit :IF", "  end")
  end

  it "marks an empty range at the end of the source with one caret" do
    diagnostic.location = [source.bytesize, source.bytesize]

    expect(set.render(color: :never, source: source)).to include("  --> (source):4:1\n  |\n4 | \n  | ^")
  end

  it "omits source context for missing or invalid byte ranges" do
    [nil, [], [-1, 2], [3, 2], [source.bytesize + 1, source.bytesize + 2], %w[1 2]].each do |range|
      diagnostic.location = range

      expect(set.render(color: :never, source: source, path: "lexer.flexr"))
        .to eq(set.render(color: :never))
    end
  end

  it "colors the first line as requested, unless NO_COLOR is set" do
    diagnostic.location = nil
    plain, *rest = set.render(color: :never).lines
    colored = ["\e[31m#{plain.chomp}\e[0m\n", *rest].join
    no_color = ENV.delete("NO_COLOR")
    expect([:always, true, false].map { |color| set.render(color: color) }).to eq([colored, colored, set.render(color: :never)])
    [true, false].each do |terminal|
      allow($stderr).to receive(:tty?).and_return(terminal)
      expect(set.render).to eq(terminal ? colored : set.render(color: :never))
    end
    ENV["NO_COLOR"] = "1"
    expect(set.render(color: :always)).to eq(set.render(color: :never))
  ensure
    ENV["NO_COLOR"] = no_color
  end

  it "can render a syntax error in source containing invalid UTF-8" do
    text = "# \xff\nrule(/\xff/)".b.force_encoding(Encoding::UTF_8)
    diagnostic.location = [text.b.index("rule"), text.bytesize]

    expect(set.render(color: :never, source: text)).to include("  --> (source):2:1\n", "2 | rule(/\uFFFD/)")
  end
end

RSpec.describe "CLI diagnostic source context" do
  let(:source) do
    <<~RUBY
      %%
      [a-z]+  skip
      if  skip
      %%
      class DiagnosticSourceFixture < Flexr::Lexer
      end
    RUBY
  end

  around do |example|
    Dir.mktmpdir("flexr-diagnostic-source") do |directory|
      @path = File.join(directory, "lexer.flexr")
      File.binwrite(@path, source)
      example.run
    end
  end

  def run_cli(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(arguments, out: output, err: errors)
    [status, output.string, errors.string]
  end

  it "shows source context for check warnings" do
    status, output, errors = run_cli("check", @path, "--color", "never")

    expect(status).to eq(0)
    expect(errors).to be_empty
    expect(output).to eq(<<~TEXT)
      warning[FLEXR-W001]: rule /if/ is unreachable (shadowed by rule /[a-z]+/)
        --> #{@path}:3:1
        |
      3 | if  skip
        | ^^^^^^^^
        help: remove it, reorder the rules, or make its language distinct
        note: example: "if" selects rule /[a-z]+/ (same length, earlier rule wins)
    TEXT
  end

  %i[table firstmatch].each do |backend|
    it "preserves the #{backend} example in JSON and generated diagnostics" do
      File.binwrite(@path, "%backend firstmatch\n#{source}") if backend == :firstmatch
      status, output, errors = run_cli("check", @path, "--format", "json")
      expect(status).to eq(0)
      expect(errors).to be_empty
      reason = backend == :firstmatch ? "first match wins, matched 2 bytes" : "same length, earlier rule wins"
      note = %(example: "if" selects rule /[a-z]+/ (#{reason}))
      expect(JSON.parse(output).first.fetch("note")).to eq(note)

      generated_path = File.join(File.dirname(@path), "lexer.rb")
      generator = Flexr::Generator.new(@path, output: generated_path)
      generator.generate
      expect(generator.diagnostics.find { |item| item.code == "FLEXR-W001" }.note).to eq(note)
      klass = load_fixture(generated_path)::DiagnosticSourceFixture
      expect(klass.__flexr_compiled.diagnostics.find { |item| item.code == "FLEXR-W001" }.note).to eq(note)
    end
  end

  it "uses original source offsets for generation failures on CRLF files" do
    File.binwrite(@path, source.gsub("\n", "\r\n"))

    status, output, errors = run_cli(@path, "--warn-as-error", "--color", "never")

    expect(status).to eq(1)
    expect(output).to be_empty
    expect(errors).to include("  --> #{@path}:3:1\n", "3 | if  skip\n",
                              "  | ^^^^^^^^\n")
  end

  it "keeps original CRLF byte ranges in check JSON and uses them for human output" do
    text = source.gsub("\n", "\r\n")
    File.binwrite(@path, text)

    status, output, errors = run_cli("check", @path, "--format", "json")

    expect(status).to eq(0)
    expect(errors).to be_empty
    expect(JSON.parse(output).first.fetch("location"))
      .to eq([text.index("if  skip"), text.index("if  skip") + "if  skip".bytesize])
    expect(run_cli("check", @path, "--color", "never")[1])
      .to include("  --> #{@path}:3:1\n", "3 | if  skip\n")
  end

  it "shows a source location for rule-file syntax errors" do
    File.binwrite(@path, "%%\na\n%%\nclass Lexer < Flexr::Lexer\nend\n")

    status, output, errors = run_cli("check", @path, "--color", "never")

    expect(status).to eq(1)
    expect(output).to be_empty
    expect(errors).to include("  --> #{@path}:", " |", "^").and match(/\Aerror\[FLEXR-E010\]: (?!.*#{Regexp.escape(@path)})/)
    expect { Flexr::Source.read(@path) }.to raise_error(Flexr::CompileError, /\A#{Regexp.escape(@path)}:2: /)
  end

  it "uses original source offsets for commands that do not evaluate the spec" do
    File.binwrite(@path, "%%\r\n)\r\n%%\r\nclass Lexer < Flexr::Lexer\r\nend\r\n")

    status, output, errors = run_cli("stats", @path, "--color", "never")

    expect(status).to eq(1)
    expect(output).to be_empty
    expect(errors).to include("  --> #{@path}:2:1\n", "2 | )\n", "  | ^")
  end

  it "preserves the diagnostic if its source file is no longer readable" do
    FileUtils.rm_f(@path)
    diagnostic = Flexr::Diagnostics.error("FLEXR-E010", "invalid source", location: [0, 1])
    error = Flexr::CompileError.new(diagnostic.message, diagnostic: diagnostic)

    expect(Flexr::CLI.render_error(error, path: @path)).to eq("error[FLEXR-E010]: invalid source")
  end
end
