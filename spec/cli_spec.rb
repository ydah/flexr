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

  it "checks generated files without writing them" do
    Dir.mktmpdir do |directory|
      spec, output, signature = %w[lexer.flexr lexer.rb lexer.rbs].map { |name| File.join(directory, name) }
      File.write(spec, "%%\na  emit :A\n%%\nclass CheckedLexer < Flexr::Lexer\nend\n")
      command = ["generate", spec, "-o", output, "--rbs", signature]
      check = lambda do
        errors = StringIO.new
        [Flexr::CLI.run([*command, "--check"], out: StringIO.new, err: errors), errors.string]
      end

      expect(check.call).to eq([1, [output, signature].map do |path|
        "error: #{path} does not exist; run the same command without --check\n"
      end.join])
      expect(Dir.children(directory)).to eq(["lexer.flexr"])

      expect(Flexr::CLI.run(command, out: StringIO.new, err: StringIO.new)).to eq(0)
      expect(check.call).to eq([0, ""])
      File.binwrite(output, File.binread(output).gsub("\n", "\r\n"))
      expect(check.call).to eq([0, ""])

      File.write(spec, File.read(spec).sub("emit :A", "emit :B"))
      before = File.binread(output)
      expect(check.call).to eq([1, [output, signature].map do |path|
        "error: #{path} is out of date; run the same command without --check\n"
      end.join])
      expect(File.binread(output)).to eq(before)
    end
  end

  it "returns usage failure for unknown flags" do
    status, _output, errors = run_cli("check", spec_path, "--not-a-real-flag")

    expect(status).to eq(2)
    expect(errors).to start_with("error: unknown option: --not-a-real-flag\n")
  end

  it "names a misspelled option" do
    expect(run_cli("check", spec_path, "--formt", "json")).to match([2, "", start_with("error: unknown option: --formt; did you mean --format?\n")])
    expect(run_cli("check", spec_path, "--formt=json")).to match([2, "", start_with("error: unknown option: --formt; did you mean --format?\n")])
    script = 'require "flexr"; Flexr::CLI.run(["check", "--portabel"])'
    expect(Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script)[1]).to start_with("error: unknown option: --portabel; did you mean --portable?\n")
  end

  it "says that an incomplete import wrote nothing and how to go on" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "inner.rex")
      output = File.join(directory, "inner.flexr")
      File.write(path, "class Inner\nrule\n  \\d+  { [:NUM, text] }\ninner\n  def x = 1\nend\n")
      message = "error: the import is incomplete, so nothing was written; correct #{path}, or add --draft to write the other rules\n"
      expect(run_cli("import", path, "-o", output)).to match([1, "", end_with(message)])
      expect(File).not_to exist(output)
      status, _output, errors = run_cli("import", path, "--draft", "-o", output)
      expect([status, errors]).to match([1, satisfy { |text| !text.include?("error:") }])
      expect(File.read(output)).to include("\\d+  emit(:NUM, text)")
    end
  end

  it "names a wrong option of certify without Ruby internals" do
    expect(run_cli("certify", spec_path, "--artifcat", "a.rb")).to match([2, "", start_with("error: invalid option: --artifcat\n")])
    expect(run_cli("certify", spec_path, "--artifact")).to match([2, "", start_with("error: missing argument: --artifact\n")])
  end

  it "reads the value of a long option after an equals sign" do
    expect(run_cli("check", "--format=json", spec_path)).to eq(run_cli("check", "--format", "json", spec_path))
    expect(run_cli("trace", spec_path, "--input=a=b")).to eq(run_cli("trace", spec_path, "--input", "a=b"))
    expect(run_cli("trace", spec_path, "--input=")).to eq(run_cli("trace", spec_path, "--input", ""))
    expect(run_cli("check", "--portable=yes", spec_path)).to match([2, "", start_with("error: --portable does not take a value\n")])
    expect(run_cli("check", "--", "--format=json")).to match([2, "", start_with("error: expected a rule file (.flexr, .l, .lex), got --format=json\n")])
  end

  it "explains wrong combinations and values of options" do
    {
      ["check", spec_path, "--format", "markdown"] => "markdown format is only valid for diff",
      ["check", spec_path, "--max-dfa-states", "many"] => '--max-dfa-states requires an integer, not "many"',
      ["explain", spec_path, "--rule", "first"] => '--rule requires an integer, not "first"',
      ["explain", spec_path, "--rule"] => "--rule requires a value",
      ["explain", spec_path, "--rule", "--residuals"] => "--rule requires a value",
      ["generate", spec_path, "--target", "go"] => 'unsupported generation target: "go"',
      ["generate", spec_path, "--ruby-regexp"] => "--ruby-regexp requires a rule file (.l, .lex, or .flexr) and --standalone",
      ["generate", spec_path, "--lrama-grammar", "a.y", "--racc-grammar", "b.y"] => "choose one parser grammar: --lrama-grammar or --racc-grammar",
      ["skeleton", spec_path, "--targets", "ruby"] => "--targets requires --verify",
      ["skeleton", spec_path, "--verify", "--targets", "ruby,go"] => "unsupported skeleton targets: ruby,go",
      ["trace", spec_path, "--generated"] => "--generated requires --input or --input-file",
      ["new"] => "a project name is required",
      ["new", "one", "two", "--parser", "racc"] => "unexpected argument: two",
      ["new", "one", "--parser", "racc", "--parser", "lrama"] => "--parser may only be given once"
    }.each { |arguments, message| expect(run_cli(*arguments)).to match([2, "", start_with("error: #{message}\n")]) }
  end

  it "shows the usage of the language server for its help and wrong options" do
    usage = "Usage: flexr lsp (--spec SPEC"
    expect(run_cli("lsp", "--help")).to match([0, start_with(usage), ""])
    expect(run_cli("lsp")).to match([2, "", start_with("error: provide one --spec or --generated path\n").and(include(usage))])
  end

  it "names a misspelled command" do
    expect(run_cli("chek", spec_path)).to match([2, "", start_with("error: unknown command: chek; did you mean check?\n")])
    expect(run_cli("expotr", spec_path, "--to", "rouge")).to match([2, "", start_with("error: unknown command: expotr; did you mean export?\n")])
    expect(run_cli("zzz")).to match([2, "", start_with("error: unknown command: zzz\n")])
  end

  it "names a missing file or directory without Ruby internals" do
    Dir.mktmpdir do |directory|
      missing = File.join(directory, "missing")

      expect(run_cli("check", "#{missing}.flexr")).to eq([1, "", "error: No such file or directory: #{missing}.flexr\n"])
      expect(run_cli("generate", spec_path, "-o", File.join(missing, "lexer.rb"))).to eq([1, "", "error: No such file or directory: #{missing}\n"])
      expect(run_cli("generate", spec_path, "-o", directory)).to match([2, "", start_with("error: the output path is a directory: #{directory}\n")])
      expect(Dir.children(directory)).to eq([])
    end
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
        <BODY>

        {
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

  it "imports flex groups without a warning about captures" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      output_path = File.join(directory, "scanner.flexr")
      File.write(path, "NUM ([0-9]+)\n%%\n{NUM}(\\.{NUM})?  return NUMBER;\n(\"a\"|b)+[(]\\(  return CALL;\n(?i:sel)  return SELECT;\n")

      expect(run_cli("import", path, "-o", output_path)).to eq([0, "", ""])
      expect(run_cli("check", output_path, "--warn-as-error")).to eq([0, "", ""])
      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(output_path).generate)::Lexer
      expect(lexer.new("1.25ab((SEL").tokens).to eq([[:NUMBER, "1.25"], [:CALL, "ab(("], [:SELECT, "SEL"]])
    end
  end

  it "imports a scanner that flex tokenizes the same way" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      output_path = File.join(directory, "scanner.flexr")
      File.write(path, <<~'LEX')
        /* Two lines
         * of comment */
        %{
        static int depth = 0;
        %}
        %option noyywrap nodefault stack outfile="lex.c" prefix="cc"
        %x COMMENT STR
        DIGIT  [0-9]
        %%
        "/*"            { yy_push_state(COMMENT); }
        <COMMENT>"*/"   { yy_pop_state(); }
        <COMMENT>.|\n   { /* skip } */ }
        \"              { BEGIN(STR); yymore(); }
        <STR>\\.        { yymore(); }
        <STR>[^\\"\n]+  { yymore(); }
        <STR>\"         { BEGIN(INITIAL); return STRING; }
        "{"             { return '{'; }  // brace
        "}"             { return '}'; }
        [[]             { return yytext[0]; }
        "ab"+           { return PAIRS; }
        [a-z]{+}[_]/"(" return CALL;
        [a-z]{-}[xy]+   { yylval.sval = strdup(yytext); return ID; }
        end$            return END;
        0x[0-9a-f]+     { yylval->ival = strtol(yytext, NULL, 16); return INT; }
        {DIGIT}+        { yylval.ival = atoi(yytext); return INT; }
        {DIGIT}+"."{DIGIT}+  {
                          yylval.fval = atof(yytext);
                          return FLOAT;
                        }
        a\ b            return SPACED;
        "\n"            { ++line_count; return '\n'; }
        " "
        "("             return OPEN;
        <<EOF>>         { return 0; }
      LEX

      status, _output, errors = run_cli("import", path, "-o", output_path)
      expect([status, errors]).to eq([0, "warning: dropped line counter line_count; the lexer tracks lineno\n"])

      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(output_path).generate)::Lexer
      input = "abab { [ 0x1f 12 1.5 /* } */ \"a\\\"b\" }f(a bend\nz"
      expect(lexer.new(input).tokens).to eq([
        [:PAIRS, "abab"], ["{", "{"], ["[", "["], [:INT, 31], [:INT, 12], [:FLOAT, 1.5], [:STRING, '"a\"b"'],
        ["}", "}"], [:CALL, "f"], [:OPEN, "("], [:SPACED, "a b"], [:END, "end"], ["\n", "\n"], [:ID, "z"]
      ])
    end
  end

  it "imports a repeated definition as one repetition" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      File.write(path, <<~'LEX')
        WS  [ \t]+
        A   a?
        %%
        {WS}*x      return X;
        {A}?b       return B;
        {A}{2}c     return C;
        [({WS}*]d   return D;
      LEX

      _status, output, _errors = run_cli("import", path)
      expect(output.lines.grep(/emit/).join).to eq(<<~'RULES')
        [\ \t]*x  emit :X
        a?b  emit :B
        (?:a?){2}c  emit :C
        [({WS}*]d  emit :D
      RULES
    end
  end

  it "imports the token calls of Bison C++ parsers" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      File.write(path, <<~'LEX')
        %%
        "+"      return yy::parser::make_PLUS(loc);
        "-"      { return Parser::make_MINUS (drv.location); }
        ";"      return yy::parser::make_SEMICOLON();
        [a-z]+   return yy::parser::make_NAME(yytext, yylloc);
        [0-9]+   return yy::parser::make_NUMBER(atoi(yytext), loc);
        "{"      return yy::parser::make_BLOCK(block);
        "\""     return yy::parser::make_STRING(buffer.str(), loc);
      LEX

      status, output, errors = run_cli("import", path, "--draft")
      expect(status).to eq(1)
      expect(output.lines.grep(/emit/).map { |line| line.split("  ").last.chomp }).to eq(
        ["emit :PLUS", "emit :MINUS", "emit :SEMICOLON", "emit :NAME, text", "emit :NUMBER, text.to_i"]
      )
      expect(errors.lines.map { |line| line[/make_\w+/] }).to eq(%w[make_BLOCK make_STRING])
    end
  end

  it "gives rules and end-of-input actions the states that flex gives them" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      output_path = File.join(directory, "scanner.flexr")
      File.write(path, <<~'LEX')
        %option noyywrap reentrant noyyalloc
        %p 5000
        %state S
        %x A B
        %%
        <INITIAL>i  return FIRST;
        <A>{ /* a scope
          } */
        x   return SCOPED;  /* the action
          ends here */
        "}"  return CLOSE;
        <<EOF>>  BEGIN(S); return END_SCOPE;
        }   /* <A> */
        [[:Digit:]]  return DIGIT;
        a   BEGIN(A); return ENTER;
        s   BEGIN(S); return SHARED;
        .|\n  return OTHER;
        <<EOF>>  return END_ALL;
      LEX

      expect(run_cli("import", path, "-o", output_path)).to eq([0, "", ""])
      expect(File.read(output_path)).to include("<initial,S,B><<EOF>>  emit :END_ALL")

      # flex 2.6.4 returns the same tokens for these inputs.
      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(output_path).generate)::Lexer
      expect(["i7si7", "ax}", "s", ""].map { |input| lexer.new(input).tokens.map(&:first) }).to eq([
        %i[FIRST DIGIT SHARED OTHER DIGIT END_ALL], %i[ENTER SCOPED CLOSE END_SCOPE END_ALL], %i[SHARED END_ALL], %i[END_ALL]
      ])
    end
  end

  it "imports flex patterns that Ruby would read differently" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      output_path = File.join(directory, "scanner.flexr")
      File.write(path, <<~'LEX')
        %option noyywrap
        %x COMMENT
        TAIL  y|z
        %%
        "/*"                 BEGIN(COMMENT);
        <COMMENT>[^*\n]*     ;
        <COMMENT>"*"+[^*/\n]*  ;
        <COMMENT>"*"+"/"     BEGIN(INITIAL);
        (?x:[0-9]+ # [0-9 \t]+ /* a / b */ ("e" [+\-]?)* )  return RADIX;
        a{1,2}?b             return NESTED;
        x+*(c|d*)            return OPTIONAL;
        w/v*                 return TRAILING;
        -/x{TAIL}            return MACRO;
        (?x:k /* / */){TAIL}  return GROUPED;
        (?i:[a-f]{-}[eg]){2}  return HEX;
        [ \n]+               ;
        .                    return ANY;
      LEX

      status, _output, errors = run_cli("import", path, "-o", output_path)
      expect([status, errors]).to eq([0, ""])

      # flex 2.6.4 returns the same tokens for this input.
      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(output_path).generate)::Lexer
      expect(lexer.new("/* a ** b */ 12#3e+e aab b xxdd c w wvv -xy -z -q Fa eF kz").tokens).to eq([
        [:RADIX, "12#3e+e"], [:NESTED, "aab"], [:NESTED, "b"], [:OPTIONAL, "xxdd"], [:OPTIONAL, "c"],
        [:TRAILING, "w"], [:TRAILING, "w"], [:ANY, "v"], [:ANY, "v"], [:MACRO, "-"], [:OPTIONAL, "x"], [:ANY, "y"],
        [:MACRO, "-"], [:ANY, "z"], [:ANY, "-"], [:ANY, "q"], [:HEX, "Fa"], [:ANY, "e"], [:ANY, "F"], [:GROUPED, "kz"]
      ])
    end
  end

  it "reports imported patterns without text and yyless after yymore" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      File.write(path, "%%\n(\"\")*  return EMPTY;\n")
      expect(run_cli("import", path)).to match([1, anything, include('pattern matches only an empty string: ("")*')])

      File.write(path, "%%\na  yymore();\nb+  { yyless(1); return B; }\n")
      expect(run_cli("import", path)).to match([0, anything, include("review the less calls")])
    end
  end

  it "writes an incomplete import only as a draft whose untranslated actions raise" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      output_path = File.join(directory, "scanner.flexr")
      File.write(path, "%%\n  int count = 0;\n[0-9]+  { count = 1; return INT; }\n[a-z]+  return ID;\n")

      expect(run_cli("import", path, "-o", output_path).first).to eq(1)
      expect(File.exist?(output_path)).to be(false)

      status, _output, errors = run_cli("import", path, "--draft", "-o", output_path)
      expect(status).to eq(1)
      expect(errors).to include("C code between rules is not imported: int count = 0;",
                                "FLEXR-TODO: manual action translation required: count = 1; return INT;")

      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(output_path).generate)::Lexer
      expect(lexer.new("ab").tokens).to eq([[:ID, "ab"]])
      expect { lexer.new("1").tokens }.to raise_error(RuntimeError, /FLEXR-TODO.*count = 1/)
    end
  end

  it "imports calls of the scanner's own functions as methods to write" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "scanner.l")
      output_path = File.join(directory, "scanner.flexr")
      File.write(path, <<~'LEX')
        %{
        void count(); int check_type();
        %}
        %%
        "if"      { count(); return(IF); }
        [a-z]+    { count (); return(check_type()); }
        [0-9]+    { yylval.n = value(yytext, 10); return NUMBER; }
        "@"       REJECT;
        "!"       { yyerror("no return value: yytext"); break; }
        "#"       { yyerror("#{1}"); }
        "$"       { unput('x'); }
        "%"       { exit(1); }
        "&"       { ECHO; REJECT; }
        .|\n      { count(); }
      LEX

      status, _output, errors = run_cli("import", path, "--draft", "-o", output_path)
      expect(status).to eq(1)
      expect(errors.lines(chomp: true)).to eq([
        *%w[count check_type value yyerror].map { |name| "warning: FLEXR-TODO: write the function #{name} as a method of the lexer" },
        *["yyerror(\"\#{1}\");", "unput('x');", "exit(1);", "ECHO; REJECT;"].map do |action|
          "warning: FLEXR-TODO: manual action translation required: #{action}"
        end
      ])

      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(output_path).generate)::Lexer
      expect { lexer.new("if").tokens }.to raise_error(RuntimeError, "FLEXR-TODO: write the function count in Ruby")
      messages = []
      lexer.class_eval do
        define_method(:count) { nil }
        define_method(:check_type) { :NAME }
        define_method(:value) { |digits, base| digits.to_i(base) }
        define_method(:yyerror) { |message| messages << message }
      end
      expect(lexer.new("if ab 12!@").tokens).to eq([[:IF, "if"], [:NAME, "ab"], [:NUMBER, 12]])
      expect(messages).to eq(["no return value: yytext"])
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
      .    { return TOKEN; }
    LEX

    status, output, errors = run_cli("import", path)

    expect(status).to eq(0)
    expect(output).to include("%option caseless", "emit :TOKEN")
    expect(errors).to be_empty
  ensure
    FileUtils.rm_f(path)
  end

  it "keeps unknown flex options explicit and incomplete" do
    path = File.join(Dir.tmpdir, "flexr-unknown-option-import-#{Process.pid}.l")
    File.write(path, <<~LEX)
      %option yylineno lex-compat
      %%
      .    ;
    LEX

    status, _output, errors = run_cli("import", path)

    expect(status).to eq(1)
    expect(errors).to include("unsupported flex option lex-compat")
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

  it "reports a rule for several states once, and only if no state can reach it" do
    Dir.mktmpdir("flexr-states-") do |directory|
      path = File.join(directory, "states.flexr")
      rules = "%x a b\n%%\nx  emit :X\n<a>k  emit :KA\n<a,b>k  emit :K\n"
      ending = "%%\nclass StatesLexer < Flexr::Lexer\nend\n"

      File.write(path, rules + ending)
      expect(run_cli("check", path, "--warn-as-error")).to eq([0, "", ""])
      expect(run_cli("generate", path, "--warn-as-error").values_at(0, 2)).to eq([0, ""])
      expect(run_cli("trace", path, "--input", "x", "--warn-as-error").values_at(0, 2)).to eq([0, ""])

      File.write(path, "#{rules}<a,b>k  emit :DEAD\n#{ending}")
      status, output, = run_cli("check", path, "--format", "json", "--warn-as-error")
      expect(status).to eq(1)
      expect(JSON.parse(output).map { |item| item.fetch("message") }).to eq(["rule /k/ is unreachable (shadowed by rule /k/)"])
      expect(run_cli("trace", path, "--input", "x", "--warn-as-error").first).to eq(1)
    end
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
      (?>a|ab)c  emit :A
      %%
      class InvalidCliLexer < Flexr::Lexer
      end
    RUBY

    status, output, errors = run_cli("check", path)

    expect(status).to eq(1)
    expect(output).to be_empty
    expect(errors).to include("FLEXR-E014", "atomic group")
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
