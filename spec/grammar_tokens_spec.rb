# frozen_string_literal: true

require "stringio"

RSpec.describe "grammar token integration" do
  around do |example|
    Dir.mktmpdir do |directory|
      @spec = File.join(directory, "lexer.flexr")
      @grammar = File.join(directory, "parse.y")
      File.write(@spec, "%emits INT PLUS EXTRA\n%%\na  emit :INT\n%%\nclass GrammarLexer < Flexr::Lexer\nend\n")
      File.write(@grammar, <<~GRAMMAR)
        %{ const char *text = "%token HIDDEN"; %}
        /* %token COMMENT */
        %token <value> INT 258 "integer"
          PLUS "+" MISSING
        %left PLUS
        %%
        expr: INT { /* %token ACTION */ };
        %%
      GRAMMAR
      example.run
    end
  end

  def run_cli(*args)
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(args, out: output, err: errors)
    [status, output.string, errors.string]
  end

  it "compares only named token declarations and locates warnings in the specification" do
    status, output, errors = run_cli("check", @spec, "--grammar", @grammar, "--format", "json")
    expect(status).to eq(0), errors
    diagnostics = JSON.parse(output).select { |entry| %w[FLEXR-W017 FLEXR-W018].include?(entry["code"]) }
    expect(diagnostics.map { |entry| entry.fetch("message") }).to eq([
      "grammar token MISSING is not declared by emits", "emitted token EXTRA is not declared by the grammar"
    ])
    expect(diagnostics.all? { |entry| entry["location"].is_a?(Array) && entry["note"].include?(@grammar) }).to be(true)
    expect(run_cli("check", @spec, "--grammar", @grammar, "--warn-as-error").first).to eq(1)
    expect(run_cli("check", @spec, "--grammar", @grammar, "--warn", "none", "--format", "json")[1]).to eq("[]\n")
  end

  it "reads token names between a %token declaration and the next one" do
    source = "NAME %token A <type> B 'c' \"D\" 12 // E\n %{ F %} G %left H %token I A %prec-x J %token K %% %token L"
    expect(Flexr::Grammar.tokens(source)).to eq(%w[A B G I K])
    expect(Flexr::Grammar.tokens("%token\nA_1 _b%left C")).to eq(%w[A_1 _b])
  end

  it "accepts tokens that only a precedence declares" do
    File.write(@grammar, "%token INT\n%left PLUS\n%precedence <n> EXTRA UNARY\n%type <n> expression\n%%\ns: INT;\n")
    _status, output, = run_cli("check", @spec, "--grammar", @grammar)
    expect(output).not_to match(/W01[78]/)

    File.write(@grammar, "%token INT\n%left PLUS\n%type <n> EXTRA\n%%\ns: INT;\n")
    expect(run_cli("check", @spec, "--grammar", @grammar)[1].scan(/FLEXR-W01[78]\]: .*/)).to eq(["FLEXR-W018]: emitted token EXTRA is not declared by the grammar"])
  end

  it "reads the token section of a Racc grammar" do
    source = "# token NO\n/* class */\nclass P < Racc::Parser\n  token A # token B\n    C 'd'\n  prechigh\n    left E\n  preclow\n  token F\n  " \
      "options no_result_var\n  expect 1\n  start s\nrule\n  s: A token G\nend\n"
    expect(Flexr::Grammar.tokens(source)).to eq(%w[A C F])
    expect(Flexr::Grammar.tokens("%token A\nclass B")).to eq(%w[A class B])
  end

  it "compares the tokens of a Racc grammar, which can leave out their declarations" do
    check = lambda do |grammar|
      File.write(@grammar, grammar)
      JSON.parse(run_cli("check", @spec, "--grammar", @grammar, "--format", "json")[1]).filter_map { |entry| entry.values_at("code", "help") if entry["code"].match?(/W01[78]/) }
    end
    rules = "rule\n  sum: INT | sum PLUS INT { result = :a }\nend\n"

    expect(check.call("class P\n  token INT PLUS MISSING\n#{rules}"))
      .to eq([["FLEXR-W017", "declare and emit MISSING, or remove it from the grammar"], ["FLEXR-W018", "add a token declaration or remove EXTRA from emits"]])
    expect(check.call("class P\n#{rules}").map(&:first)).to eq(["FLEXR-W018"])
    expect(check.call("class P\n#{rules.sub('PLUS INT', 'PLUS INT EXTRA')}")).to be_empty
  end

  it "exports names as Lrama declarations and rejects names that cannot be exported" do
    expect(run_cli("tokens", @spec, "--format", "lrama")).to eq([0, "%token INT PLUS EXTRA\n", ""])
    File.write(@spec, "%keywords INT \"not-a-name\"\n%%\n[a-z-]+  emit :INT\n%%\nclass GrammarLexer < Flexr::Lexer\nend\n")
    expect(run_cli("tokens", @spec, "--format", "lrama").first).to eq(2)
    expect(run_cli("stats", @spec, "--format", "lrama").first).to eq(2)
  end

  it "requires a grammar file and limits grammar checking to check" do
    expect(run_cli("check", @spec, "--grammar", "#{@grammar}.missing").first).to eq(1)
    expect(run_cli("tokens", @spec, "--grammar", @grammar).first).to eq(2)
  end
end
