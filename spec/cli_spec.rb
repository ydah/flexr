# frozen_string_literal: true

require "stringio"
require "open3"
require "rbconfig"

RSpec.describe Flexr::CLI do
  let(:spec_path) { File.expand_path("fixtures/generated.flexr", __dir__) }

  def run_cli(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = described_class.run(arguments, out: output, err: errors)
    [status, output.string, errors.string]
  end

  it "accepts the documented validation and generation flags" do
    status, output, errors = run_cli(
      "check", spec_path,
      "--backend", "direct", "--token-kind", "struct", "--accel", "none",
      "--standalone", "--table-compression", "rows", "--table-format", "packed",
      "--max-dfa-states", "100", "--warn", "none", "--color", "never", "--format", "json"
    )

    expect(status).to eq(0)
    expect(output).to eq("[]\n")
    expect(errors).to be_empty
  end

  it "generates a standalone lexer that loads without the flexr gem" do
    output_path = File.join(Dir.tmpdir, "flexr-standalone-#{Process.pid}.rb")

    status, output, errors = run_cli(spec_path, "--standalone", "-o", output_path)

    expect(status).to eq(0)
    expect(output).to be_empty
    expect(errors).to be_empty
    expect(File.read(output_path)).not_to include('require "flexr"')
    script = <<~RUBY
      load ARGV.fetch(0)
      abort "standalone lexer was not loaded" unless defined?(GeneratedFixture::Lexer)
      abort "standalone lexer returned the wrong tokens" unless
        GeneratedFixture::Lexer.new("42").tokens == [[:INT, 42]]
    RUBY
    _stdout, stderr, child_status = Open3.capture3(RbConfig.ruby, "-e", script, output_path)

    expect(child_status).to be_success, stderr
  ensure
    FileUtils.rm_f(output_path) if output_path
  end

  it "returns usage failure for unknown flags" do
    status, _output, errors = run_cli("check", spec_path, "--not-a-real-flag")

    expect(status).to eq(2)
    expect(errors).to include("unknown option")
  end

  it "turns unexpected command failures into a CLI error" do
    allow(described_class).to receive(:execute).and_raise(RuntimeError, "unexpected test failure")

    status, _output, errors = run_cli("check", spec_path)

    expect(status).to eq(1)
    expect(errors).to include("error: RuntimeError: unexpected test failure")
  end

  it "imports a basic flex specification into a rule file" do
    path = File.join(Dir.tmpdir, "flexr-import-#{Process.pid}.l")
    File.write(path, <<~LEX)
      %x STRING
      %token WORD
      %%
      [a-z]+    { return WORD; }
      "<"       { BEGIN(STRING); }
      <STRING>[^>]+  ECHO;
      %%
      /* footer */
    LEX

    status, output, errors = run_cli("import", path)

    expect(status).to eq(0)
    expect(output).to include("class Lexer < Flexr::Lexer", "%emits WORD", "begin_state :STRING")
    expect(output).to include("%x STRING", "<STRING>[^>]+")
    expect(output).not_to include("FLEXR-TODO")
    expect(errors).to be_empty
  ensure
    FileUtils.rm_f(path)
  end

  it "imports shared actions, state blocks and transitions to INITIAL with their flex meaning" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      output_path = File.join(directory, "scanner.flexr")
      File.write(path, <<~LEX)
        %x BODY
        %%
        [0-9]+   return NUMBER;
        "a"      |
        "b"      return LETTER;
        "<"      BEGIN BODY;
        <BODY>{
          ">"    {
            BEGIN(INITIAL);
            return CLOSE;
          }
          [a-z]  return TEXT;
        }
        <*>"@"   return AT;
        "."      |
        <<EOF>>  return STOP;
      LEX

      status, _output, errors = run_cli("import", path, "-o", output_path)
      expect([status, errors]).to eq([0, ""])
      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(output_path).generate)::Lexer
      expect(lexer.new("1ab<a@>a@.").tokens).to eq([
        [:NUMBER, "1"], [:LETTER, "a"], [:LETTER, "b"], [:TEXT, "a"], [:AT, "@"], [:CLOSE, ">"],
        [:LETTER, "a"], [:AT, "@"], [:STOP, "."], [:STOP, ""]
      ])
    end
  end

  it "reports an imported shared action without a following rule" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      File.write(path, "%%\n\"a\"  |\n%%\n")
      status, _output, errors = run_cli("import", path)
      expect(status).to eq(1)
      expect(errors).to include("no rule follows an action of |")
    end
  end

  it "writes a complete import to the requested output path" do
    path = File.join(Dir.tmpdir, "flexr-complete-import-#{Process.pid}.l")
    output_path = "#{path}.flexr"
    File.write(path, <<~LEX)
      %token WORD
      %%
      [a-z]+    { return WORD; }
    LEX

    status, output, errors = run_cli("import", path, "-o", output_path)

    expect(status).to eq(0)
    expect(output).to be_empty
    expect(errors).to be_empty
    expect(File.read(output_path)).to include("class Lexer < Flexr::Lexer", "%emits WORD")
    expect(run_cli("check", output_path).first).to eq(0)
  ensure
    FileUtils.rm_f(path)
    FileUtils.rm_f(output_path)
  end

  it "imports flex options that Flexr satisfies and translates caseless" do
    path = File.join(Dir.tmpdir, "flexr-yylineno-import-#{Process.pid}.l")
    File.write(path, <<~LEX)
      %option yylineno noyywrap nounput noinput
      %option case-insensitive
      %%
      .    { value = lineno; return TOKEN; }
    LEX

    status, output, errors = run_cli("import", path)

    expect(status).to eq(0)
    expect(output).to include("%option caseless", "value = lineno", "emit :TOKEN")
    expect(errors).to be_empty
  ensure
    FileUtils.rm_f(path)
  end

  it "keeps unknown flex options explicit and incomplete" do
    path = File.join(Dir.tmpdir, "flexr-unknown-option-import-#{Process.pid}.l")
    File.write(path, <<~LEX)
      %option yylineno reentrant
      %%
      .    ;
    LEX

    status, _output, errors = run_cli("import", path)

    expect(status).to eq(1)
    expect(errors).to include("unsupported flex option reentrant")
  ensure
    FileUtils.rm_f(path)
  end

  it "reports a concrete Rexical first-match counterexample" do
    path = File.join(Dir.tmpdir, "flexr-rexical-import-#{Process.pid}.rex")
    File.write(path, <<~REX)
      class RexicalFixture
        rule
          /a/  { return A; }
          /aa/ { return AA; }
        end
      end
    REX

    status, output, errors = run_cli("import", path)

    expect(status).to eq(0)
    expect(output).to include("emit :A", "emit :AA")
    expect(errors).to include("Rexical uses first-match semantics",
                              "Rexical rules 0 and 1",
                              '"aa" is a counterexample')
  ensure
    FileUtils.rm_f(path)
  end

  it "retains an absence group in an imported Ruby regexp" do
    Dir.mktmpdir("flexr-absence-import") do |directory|
      input = File.join(directory, "lexer.rex")
      spec = File.join(directory, "lexer.flexr")
      File.write(input, <<~REX)
        rule
          /x(?~ab)/ { return ABSENT; }
        end
      REX

      status, _, warnings = run_cli("import", input, "-o", spec)
      expect(status).to eq(0), warnings
      expect(File.read(spec)).to include("x(?~ab)")
      status, _, errors = run_cli("check", spec)
      expect(status).to eq(0), errors
    end
  end

  it "finds Rexical counterexamples beyond the literal candidate bound" do
    path = File.join(Dir.tmpdir, "flexr-rexical-long-counterexample-#{Process.pid}.rex")
    File.write(path, <<~REX)
      rule
        /a{5}/ { return FIVE; }
        /a{6}/ { return SIX; }
      end
    REX

    status, _output, errors = run_cli("import", path)

    expect(status).to eq(0)
    expect(errors).to include('"aaaaaa" is a counterexample')
  ensure
    FileUtils.rm_f(path)
  end

  it "does not claim a Rexical semantic difference without a witness" do
    path = File.join(Dir.tmpdir, "flexr-rexical-no-witness-#{Process.pid}.rex")
    File.write(path, <<~REX)
      rule
        /a/ { return A; }
        /b/ { return B; }
      end
    REX

    status, _output, errors = run_cli("import", path)

    expect(status).to eq(0)
    expect(errors).to include("Rexical uses first-match semantics")
    expect(errors).not_to include("counterexample")
  ensure
    FileUtils.rm_f(path)
  end

  it "reports incomplete imports without emitting a rule file" do
    path = File.join(Dir.tmpdir, "flexr-incomplete-import-#{Process.pid}.l")
    File.write(path, <<~LEX)
      %%
      .    { printf("%s", yytext); }
    LEX

    status, output, errors = run_cli("import", path)

    expect(status).to eq(1)
    expect(output).to be_empty
    expect(errors).to include("FLEXR-TODO", "manual action translation required")
  ensure
    FileUtils.rm_f(path)
  end

  it "does not create or overwrite an output file for an incomplete import" do
    path = File.join(Dir.tmpdir, "flexr-incomplete-output-#{Process.pid}.l")
    output_path = "#{path}.flexr"
    missing_output_path = "#{path}.missing.flexr"
    File.write(path, <<~LEX)
      %%
      .    { printf("%s", yytext); }
    LEX
    File.write(output_path, "keep this existing output\n")

    status, output, errors = run_cli("import", path, "-o", output_path)

    expect(status).to eq(1)
    expect(output).to be_empty
    expect(errors).to include("FLEXR-TODO", "manual action translation required")
    expect(File.read(output_path)).to eq("keep this existing output\n")

    status, output, errors = run_cli("import", path, "-o", missing_output_path)

    expect(status).to eq(1)
    expect(output).to be_empty
    expect(errors).to include("FLEXR-TODO", "manual action translation required")
    expect(File).not_to exist(missing_output_path)
  ensure
    FileUtils.rm_f(path)
    FileUtils.rm_f(output_path)
    FileUtils.rm_f(missing_output_path)
  end

  it "supports version and rule-filtered explain output" do
    version_status, version, = run_cli("--version")
    explain_status, explanation, = run_cli("explain", spec_path, "--rule", "0")

    expect(version_status).to eq(0)
    expect(version).to eq("#{Flexr::VERSION}\n")
    expect(explain_status).to eq(0)
    expect(explanation).to include("rule 0:")
  end

  it "renders warning diagnostics as one JSON document" do
    path = File.join(Dir.tmpdir, "flexr-warning-#{Process.pid}.flexr")
    File.write(path, <<~RUBY)
      %%
      a  skip
      a  skip
      %%
      class WarningLexer < Flexr::Lexer
      end
    RUBY

    status, output, errors = run_cli("check", path, "--format", "json", "--warn", "all")
    expect(status).to eq(0)
    expect(JSON.parse(output).map { |item| item.fetch("code") }).to include("FLEXR-W001")
    expect(errors).to be_empty
  ensure
    FileUtils.rm_f(path)
  end

  it "renders compiler diagnostics raised during check" do
    path = File.join(Dir.tmpdir, "flexr-cli-diagnostic-#{Process.pid}.flexr")
    File.write(path, <<~RUBY)
      %%
      (?>a)b  emit :A
      %%
      class InvalidCliLexer < Flexr::Lexer
      end
    RUBY

    status, output, errors = run_cli("check", path)

    expect(status).to eq(1)
    expect(output).to be_empty
    expect(errors).to include("FLEXR-E014", "atomic groups")
  ensure
    FileUtils.rm_f(path)
  end

  it "reports undeclared emit tokens during check" do
    path = File.join(Dir.tmpdir, "flexr-undeclared-#{Process.pid}.flexr")
    File.write(path, <<~RUBY)
      %emits A
      %%
      a  emit :B
      %%
      class UndeclaredLexer < Flexr::Lexer
      end
    RUBY

    status, output, errors = run_cli("check", path, "--format", "json", "--warn", "all")
    expect(status).to eq(0)
    expect(JSON.parse(output).map { |item| item.fetch("code") }).to include("FLEXR-W014")
    expect(errors).to be_empty
  ensure
    FileUtils.rm_f(path)
  end

  it "includes actionable help for compiler warnings" do
    path = File.join(Dir.tmpdir, "flexr-warning-help-#{Process.pid}.flexr")
    File.write(path, <<~RUBY)
      %emits DECLARED
      %x unused
      %%
      (a)  emit :UNDECLARED
      %%
      class WarningHelpLexer < Flexr::Lexer
      end
    RUBY

    status, output, errors = run_cli("check", path, "--format", "json", "--warn", "all")
    diagnostics = JSON.parse(output)
    codes = diagnostics.to_h { |diagnostic| [diagnostic.fetch("code"), diagnostic] }

    expect(status).to eq(0)
    expect(codes.fetch("FLEXR-W002").fetch("help")).not_to be_empty
    expect(codes.fetch("FLEXR-W013").fetch("help")).not_to be_empty
    expect(codes.fetch("FLEXR-W014").fetch("help")).not_to be_empty
    expect(errors).to be_empty
  ensure
    FileUtils.rm_f(path) if path
  end
end
