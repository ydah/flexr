# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"
require "flexr/javascript"

RSpec.describe "TypeScript declarations" do
  support = File.expand_path("support/typescript", __dir__)
  compiler = File.join(support, "node_modules/typescript/bin/tsc")

  rules = <<~'SPEC'
    %emits UNUSED
    %x str
    %keywords WORD "if" "let"
    %%
    [a-z日]+  emit :WORD
    [0-9]+  emit :INT, 1
    0x[0-9a-f]+  emit :HEX, text.to_i(16)
    ":"[a-z]+  emit :NAME, text[1..].to_sym
    "`"[^`]*"`"  emit :RAW, text[1...-1]
    [0-9]+\.[0-9]+  emit :FLOAT, text.to_f
    "#t"  emit :BOOL, true
    "#f"  emit :BOOL, false
    "#s"  emit :SYM, :sym
    "#b"  emit :BIG, 123456789012345678901234567890
    \'[^']*\'  emit :Q, text.byteslice(1...-1)
    "~"  emit nil
    \"  push :str
    <str>[^"]+  emit :"s-t"
    <str>\"  pop
    [ \n]+ [channel: :trivia]  emit :WS
    <<EOF>>  emit :EOF
    %%
    class TypedLexer < Flexr::Lexer
    end
  SPEC

  around do |example|
    Dir.mktmpdir("flexr-dts-") do |directory|
      @directory = directory
      @spec = path("lexer.flexr")
      File.write(@spec, rules)
      example.run
    end
  end

  def path(name) = File.join(@directory, name)

  def generate(*options)
    out = StringIO.new
    err = StringIO.new
    status = Flexr::CLI.run(["generate", @spec, *options], out: out, err: err)
    [status, err.string]
  end

  it "gives each token kind the type of its value" do
    expect(generate("--target", "js", "-o", path("lexer.mjs"), "--dts", path("lexer.d.mts"))).to eq([0, ""])
    declarations = File.read(path("lexer.d.mts"))

    expect(declarations).to include(
      'export type State = "initial" | "str";', 'export type Channel = "default" | "trivia";',
      'export type TokenType = "UNUSED" | "WORD" | "IF" | "LET" | "INT" | "HEX" | "NAME" | "RAW" | "FLOAT" | "BOOL" | "SYM" | "BIG" | "Q" | "s-t" | "WS" | "EOF";'
    )
    expect(declarations.scan(/^  \| TokenOf<(.+), (.+)>;?$/)).to eq([
      ['"error"', "string | Uint8Array"], ['"WORD"', "string"], ['"IF"', "string"], ['"LET"', "string"], ['"INT"', "1"],
      ['"HEX"', "number | bigint"], ['"NAME"', "symbol"], ['"RAW"', "string | null"],
      ['"FLOAT"', "number"], ['"BOOL"', "true | false"], ['"SYM"', "symbol"], ['"BIG"', "bigint"],
      ['"Q"', "string | Uint8Array | null"], %w[null string], ['"s-t"', "string"], ['"WS"', "string"], ['"EOF"', "string"]
    ])
  end

  it "declares any string as the type of a token whose type is its text" do
    File.write(@spec, "%%\n[-+]  emit text\n[0-9]+  emit :INT, text.to_i\n%%\nclass TypedLexer < Flexr::Lexer\nend\n")
    expect(generate("--target", "js", "-o", path("lexer.mjs"), "--dts", path("lexer.d.mts"))).to eq([0, ""])

    expect(File.read(path("lexer.d.mts"))).to include("export type TokenType = string;", "| TokenOf<string, string>", '| TokenOf<"INT", number | bigint>')
  end

  it "declares the public members of the module" do
    runtime = File.read(Flexr::JavaScript::RUNTIME_PATH)
    lexer = runtime[/^class FlexrLexer \{.*?^\}/m]
    members = lexer.scan(/^  (?:get |\*)?([a-z]\w*)\(.*\{$/).flatten - ["constructor"]
    declared = File.read(Flexr::JavaScript::DECLARATIONS_PATH)[/^export interface Lexer .*?^\}/m]

    expect(declared.scan(/^  (?:readonly )?(\w+)[(:]/).flatten).to match_array(members)
  end

  it "checks the declarations with --check and needs the JavaScript target" do
    options = ["--target", "js", "-o", path("lexer.mjs"), "--dts", path("lexer.d.mts")]
    generate(*options)
    expect(generate(*options, "--check").first).to eq(0)
    File.write(path("lexer.d.mts"), "")
    expect(generate(*options, "--check")).to match([1, /lexer\.d\.mts/])
    expect(generate("-o", path("lexer.rb"), "--dts", path("lexer.d.mts")).last).to include("--dts requires --target js")
    expect(generate("--target", "js", "-o", path("a.mjs"), "--dts", path("a.mjs")).last).to include("must use different paths")
  end

  it "does not overwrite the rule file with the module or its declarations" do
    [["-o", @spec], ["-o", path("lexer.mjs"), "--dts", @spec]].each do |outputs|
      expect(generate("--target", "js", *outputs)).to match([2, /refusing to overwrite input file/])
      expect(File.read(@spec)).to eq(rules)
      expect(File).not_to exist(path("lexer.mjs"))
    end
  end

  it "compiles uses of the lexer and rejects mistakes" do
    unless File.file?(compiler)
      raise "FLEXR_REQUIRE_TYPESCRIPT is set but TypeScript is not installed" if ENV["FLEXR_REQUIRE_TYPESCRIPT"]

      skip "Install TypeScript with npm ci --prefix spec/support/typescript"
    end

    generate("--target", "js", "-o", path("lexer.mjs"), "--dts", path("lexer.d.mts"))
    FileUtils.cp(File.join(support, "use.mts"), path("use.mts"))
    output, status = Open3.capture2e(ENV.fetch("NODE", "node"), compiler, "--noEmit", "--strict", "--target", "es2022",
                                     "--lib", "es2022,dom", "--module", "nodenext", path("use.mts"))
    expect([output, status.exitstatus]).to eq(["", 0])
  end
end
