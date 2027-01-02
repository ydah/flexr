# frozen_string_literal: true

require "stringio"

RSpec.describe "lex-style rule files" do
  let(:source) do
    <<~'RULES'
      %x GROUP
      LETTER    [a-z]
      WORD      {LETTER}+
      COLON     [ ]*:
      %%
      [ ]+             skip
      "if"             emit :IF
      {WORD}/{COLON}   word :LABEL
      {WORD}           word :NAME
      ":"              emit :COLON
      "(*"             begin_state :GROUP
      <GROUP>"*)"      begin_state :initial
      <GROUP>[a-z/]+   emit :GROUP_TEXT
      \/               emit :SLASH
      %%
      class RuleFileLexer < Flexr::Lexer
        def word(kind)
          emit kind, text.upcase
        end
      end
    RULES
  end

  it "generates a lexer for longest matches, trailing context and exclusive states" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "lexer.l")
      output = File.join(dir, "lexer.rb")
      File.write(path, source)
      errors = StringIO.new
      status = Flexr::CLI.run(["generate", path, "-o", output], err: errors)
      expect(status).to eq(0), errors.string

      scope = Module.new
      load output, scope
      expect(scope::RuleFileLexer.new("if iffy label : (*if/path*)/").tokens).to eq([
        [:IF, "if"], [:NAME, "IFFY"], [:LABEL, "LABEL"], [:COLON, ":"],
        [:GROUP_TEXT, "if/path"], [:SLASH, "/"]
      ])
    end
  end

  it "checks the rule file and traces matches from the original input" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "lexer.lex")
      File.write(path, source)
      output = StringIO.new
      errors = StringIO.new
      expect(Flexr::CLI.run(["check", path], out: output, err: errors)).to eq(0), errors.string

      output = StringIO.new
      status = Flexr::CLI.run(["trace", path, "--input", "if iffy", "--format", "json"], out: output, err: errors)
      expect(status).to eq(0), errors.string
      expect(JSON.parse(output.string).fetch("steps").map { |step| step.fetch("text") }).to eq(["if", " ", "iffy"])
    end
  end

  it "loads the language server lexer without defining global constants" do
    require_relative "../lib/flexr/lsp"
    Dir.mktmpdir do |dir|
      path = File.join(dir, "lexer.l")
      File.write(path, source)
      expect(Flexr::LSP.load_lexer(path).new("if").tokens).to eq([[:IF, "if"]])
      expect(Object.const_defined?(:RuleFileLexer, false)).to be(false)
    end
  end

  it "compares interpreted, generated, and standalone benchmark results" do
    require_relative "../benchmark/run"
    Dir.mktmpdir do |dir|
      path = File.join(dir, "lexer.lex")
      input = File.join(dir, "input")
      File.write(path, source)
      File.write(input, "if iffy")
      args = ["--spec", path, "--input-file", input, "--iterations", "1", "--verify-parity", "--json"]
      output = StringIO.new
      errors = StringIO.new
      expect(Flexr::Benchmarking.run(args, out: output, err: errors)).to eq(0), errors.string
      expect(JSON.parse(output.string)).to include("tokens" => 2, "parity_verified" => true)
      expect(Object.const_defined?(:RuleFileLexer, false)).to be(false)
    end
  end

  it "protects a rule file from Ruby DSL fixes" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "lexer.l")
      File.write(path, source)
      errors = StringIO.new
      expect(Flexr::CLI.run(["fix", path, "--accept-changes"], out: StringIO.new, err: errors)).to eq(2)
      expect(errors.string).to include("unknown command: fix")
      expect(File.read(path)).to eq(source)
    end
  end

  it "continues a definition after an unescaped backslash" do
    rules = <<~'RULES'
      SIGN       "+"|\
                 "-"
      BACKSLASH  \\
      %%
      {SIGN}       emit :SIGN
      {BACKSLASH}  emit :BACKSLASH
      %%
      class Signs < Flexr::Lexer
      end
    RULES
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("signs.flexr", rules))
    expect(scope::Signs.new("+\\-").tokens).to eq([[:SIGN, "+"], [:BACKSLASH, "\\"], [:SIGN, "-"]])
  end

  it "keeps Unicode property names distinct from pattern names" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "letters.flexr")
      File.write(path, <<~'RULES')
        L       [0-9]
        LETTER  \p{L}
        %%
        {LETTER}+  emit :LETTERS
        {L}+       emit :DIGITS
        %%
        class Letters < Flexr::Lexer
        end
      RULES
      generated = Flexr::Generator.new(path).generate
      scope = Flexr::Source.load_ruby(generated)
      expect(scope::Letters.new("猫42").tokens).to eq([[:LETTERS, "猫"], [:DIGITS, "42"]])
    end
  end

  it "runs action blocks, shared actions, state lists and state blocks alike in every mode" do
    rules = <<~RULES
      %x comment
      %s tag
      %%
      "if"      |
      "unless"  emit :CONDITION
      [a-z]+    {
        # a brace } in a comment, and "}" in a string
        note = <<~TEXT
          kept
            as is }
        TEXT
        emit :WORD, [text.upcase, note]
      }
      "<"       {
        begin_state :tag
        emit :OPEN
      }
      "/*"      { begin_state :comment }
      <tag>{
        ">"     { begin_state :initial; emit :CLOSE }
        [0-9]+  {
          emit :NUMBER, text.to_i
        }
      }
      <comment>{
        "*/"    begin_state :initial
        <<EOF>> {
          emit :UNTERMINATED
        }
        [^*@]+|"*"  {}
      }
      <initial,tag>[ ]+  skip
      <*>"@"    emit :AT
      %%
      class Blocks < Flexr::Lexer
      end
    RULES
    expected = [[:CONDITION, "if"], [:CONDITION, "unless"], [:WORD, ["AB", "kept\n  as is }\n"]], [:OPEN, "<"],
                [:NUMBER, 12], [:AT, "@"], [:CLOSE, ">"], [:AT, "@"], [:AT, "@"], [:UNTERMINATED, ""]]
    Dir.mktmpdir do |dir|
      path = File.join(dir, "blocks.flexr")
      File.write(path, rules)
      sources = [Flexr::Source.ruby_source(path), Flexr::Generator.new(path).generate,
                 Flexr::Generator.new(path, options: { backend: :direct }).generate]
      sources.each do |ruby|
        lexer = Flexr::Source.load_ruby(ruby)::Blocks
        expect(lexer.new("if unless ab < 12 @ > /* x @ */ @ /* z").tokens).to eq(expected)
      end
      expect(Flexr::Source.read(path).rules.map(&:states).last(2)).to eq([[:initial], [:comment]])
    end
  end

  it "keeps interpolation syntax in patterns as text when the generated file loads" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, <<~'RULES')
        %%
        a#{2}/#{       emit :TWO
        "#{raise(1)}"  emit :CODE
        "#$x"|"#@y"    emit :VARIABLE
        [a-z #{]       emit :ANY
        %%
        class InterpolationLexer < Flexr::Lexer
        end
      RULES
      input = "a##\#{raise(1)}\#$x\#@yb"
      expected = [[:TWO, "a##"], [:CODE, "\#{raise(1)}"], [:VARIABLE, "\#$x"], [:VARIABLE, "\#@y"], [:ANY, "b"]]

      sources = [Flexr::Source.ruby_source(path)] + [{}, { backend: :direct }, { backend: :firstmatch }].map do |options|
        Flexr::Generator.new(path, options: options).generate
      end
      sources.each do |generated|
        expect(Flexr::Source.load_ruby(generated)::InterpolationLexer.new(input).tokens).to eq(expected)
      end
    end
  end

  it "keeps an end-of-input action for each listed state, inclusive or not" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, <<~RULES)
        %s TAG
        %x TEXT
        %%
        t  begin_state :TAG
        x  begin_state :TEXT
        <*><<EOF>>  emit :END
        %%
        class EndLexer < Flexr::Lexer
        end
      RULES

      [Flexr::Source.ruby_source(path), Flexr::Generator.new(path).generate].each do |source|
        lexer = Flexr::Source.load_ruby(source)::EndLexer
        expect(["", "t", "x"].map { |input| lexer.new(input).tokens }).to eq([[[:END, ""]]] * 3)
      end
    end
  end

  it "reads the effects of a block of portable operations" do
    rules = <<~RULES
      %x string
      %%
      "'"  {
        begin_state :string

        emit :OPEN
      }
      <string>"'"  { begin_state :initial; emit :CLOSE }
      %%
      class Quotes < Flexr::Lexer
      end
    RULES
    Dir.mktmpdir do |dir|
      path = File.join(dir, "quotes.flexr")
      File.write(path, rules)
      expect(Flexr::Source.read(path).rules.map(&:action_steps)).to eq([
        [%i[begin_state string], %i[emit OPEN]], [%i[begin_state initial], %i[emit CLOSE]]
      ])
      errors = StringIO.new
      expect(Flexr::CLI.run(["check", path, "--portable"], out: StringIO.new, err: errors)).to eq(0), errors.string
    end
  end

  it "ignores case in every pattern with %option caseless, wherever it is declared" do
    rules = <<~RULES
      WORD  [a-z]+
      KIND  "int"|"text"
      %option caseless
      %%
      "select"       emit :SELECT
      {KIND}         emit :KIND
      {WORD}/"END"   emit :PREFIX
      {WORD}         emit :WORD
      (?-i:X)[0-9]+  emit :EXACT
      "é"            emit :ACCENT
      [0-9 ]         skip
      %%
      class Caseless < Flexr::Lexer
      end
    RULES
    Dir.mktmpdir do |dir|
      path = File.join(dir, "caseless.flexr")
      File.write(path, rules)
      sources = [Flexr::Source.ruby_source(path)] +
        [{}, { standalone: true }, { backend: :direct }].map { |options| Flexr::Generator.new(path, options: options).generate }
      sources.each do |source|
        tokens = Flexr::Source.load_ruby(source)::Caseless.new("SeLeCt InT Fooend X12 x1 É").tokens
        expect(tokens).to eq([[:SELECT, "SeLeCt"], [:KIND, "InT"], [:PREFIX, "Foo"], [:WORD, "end"], [:EXACT, "X12"],
                              [:WORD, "x"], [:ACCENT, "É"]])
      end
    end
  end

  {
    "%option unicdoe" => "unsupported option: :unicdoe",
    "%backend tabel" => "unsupported backend: :tabel (supported: table, direct, firstmatch, auto)",
    "%encoding nope" => "unknown encoding name - nope",
    "%encoding EUC-JP" => "flexr supports UTF-8 and BINARY only",
    "%option max_backreference_expansion: 0" => "max_backreference_expansion must be an Integer"
  }.each do |declaration, message|
    it "locates the invalid declaration #{declaration}" do
      source = "%x other\n#{declaration}\n%%\na  skip\n%%\nclass Broken < Flexr::Lexer\nend\n"
      expect { Flexr::Source.ruby_source("broken.flexr", source) }.to raise_error(Flexr::CompileError) { |error|
        expect(error.message).to include(message)
        expect(error.diagnostic.location).to eq([9, 9 + declaration.bytesize])
      }
    end
  end

  {
    "WORD" => "missing definition after WORD",
    "WORD [a-z] x" => "unexpected text in definition WORD",
    "%s 1a" => "invalid or duplicate state 1a",
    "%s other" => "invalid or duplicate state other",
    "%s initial" => "invalid or duplicate state initial",
    "%emits A-B" => "invalid token name",
    "%shortest missing" => "unknown shortest state",
    "%backend table direct" => "expected one value for %backend",
    "%missing a" => "unknown directive %missing",
    '%keywords 1 "a"' => "expected a base token for %keywords",
    "%keywords WORD" => "expected quoted keywords",
    '%keywords WORD "a" b' => "expected quoted keywords",
    '%keywords WORD "a" => :X "a" => :Y' => 'keyword "a" has conflicting types for :WORD',
    "%indentation newline: :N, 1" => "expected an option name"
  }.each do |declaration, message|
    it "locates the incomplete definition #{declaration}" do
      source = "%x other\n#{declaration}\n%%\na  skip\n%%\nclass Broken < Flexr::Lexer\nend\n"
      expect { Flexr::Source.ruby_source("broken.flexr", source) }.to raise_error(Flexr::CompileError) { |error|
        expect(error.diagnostic.message).to eq(message)
        expect(error.diagnostic.location).to eq([9, 9 + declaration.bytesize])
      }
    end
  end

  it "lists the declarations in the help for an unknown directive" do
    source = "%state value other\n%%\na  skip\n%%\nclass Broken < Flexr::Lexer\nend\n"
    expect { Flexr::Source.ruby_source("broken.flexr", source) }.to raise_error(Flexr::CompileError, /unknown directive %state/) { |error|
      expect(error.diagnostic.help).to start_with("supported: %s and %x for states, %accel, %backend,")
    }
  end

  it "names the start state in the help for <INITIAL>" do
    source = "%%\n<INITIAL>a  skip\n%%\nclass Broken < Flexr::Lexer\nend\n"
    expect { Flexr::Source.ruby_source("broken.flexr", source) }.to raise_error(Flexr::CompileError, /unknown state INITIAL/) { |error|
      expect(error.diagnostic.help).to eq("write <initial> for the state in which a lexer starts")
    }
  end

  it "says how to complete a rule file and names a similar definition" do
    {
      "a  emit :A\n" => "start the name with an uppercase letter; write rules after the %% line",
      "%%\na  emit :A\n" => "write %% before the rules, and %% and a class after them",
      "%%\na  emit :A\n%%\n" => "write one class, such as class Lexer < Flexr::Lexer, after the second %% line",
      "DIGIT [0-9]\n%%\n{DIGT}  skip\n%%\n" => "did you mean {DIGIT}?",
      "DIGIT [0-9]\n%%\n{NAME}  skip\n%%\n" => "define NAME before the first %% line"
    }.each do |source, help|
      expect { Flexr::Source.ruby_source("broken.flexr", source) }.to raise_error(Flexr::CompileError) { |error| expect(error.diagnostic.help).to eq(help) }
    end
  end

  it "rejects exact keyword spellings with %option caseless" do
    source = "%keywords ID \"if\"\n%option caseless\n%%\n[a-z]+  emit :ID\n%%\nclass Broken < Flexr::Lexer\nend\n"
    expect { Flexr::Source.ruby_source("broken.flexr", source) }.to raise_error(Flexr::CompileError) { |error|
      expect(error.message).to include("broken.flexr:1: %keywords matches exact spellings")
      expect(error.diagnostic.location).to eq([0, 17])
    }
  end

  {
    "an unclosed action" => ["a  {\n  emit :A\n", 3, "expected } at the indentation of the rule"],
    "Ruby after an opening brace" => ["a  { emit :A\n}\n", 3, "expected } at the end of the line"],
    "an unclosed state block" => ["<other>{\na  skip\n", 3, "expected } to close the state block"],
    "a shared action without a following rule" => ["b  skip\na  |\n", 4, "expected a rule after |"],
    "an unknown state in a list" => ["<initial,missing>a  skip\n", 3, "unknown state missing"],
    "a second EOF action of a state" => ["<<EOF>>  emit :A\n<<EOF>>  emit :B\n", 4, "duplicate EOF action for initial"],
    "an option list without its bracket" => ["a  [priority: 1]\n", 3, "expected ] and an action"],
    "an unknown rule option" => ["a  [prio: 1] emit :A\n", 3, "unknown rule option prio"],
    "a repeated rule option" => ["a  [priority: 1, priority: 2] emit :A\n", 3, "duplicate option priority"],
    "an option value without quotes" => ["a  [emits: x] emit :A\n", 3, "expected a symbol, number, string or list"],
    "a list without a comma" => ["a  [emits: [:A :B]] emit :A\n", 3, "unterminated option list"],
    "text after a list" => ["a  [emits: [:A, :B] emit :A\n", 3, "unexpected text after options"],
    "a codepoint above the last one" => ["\"\\u{110000}\"  skip\n", 3, "invalid Unicode codepoint in a quoted literal"],
    "a surrogate codepoint" => ["\"\\uD800\"  skip\n", 3, "invalid Unicode codepoint in a quoted literal"],
    "an open quoted literal" => ["\"a  skip\n", 3, "unterminated quoted literal"],
    "an open character class" => ["[a-z  skip\n", 3, "unterminated character class"],
    "an unknown definition" => ["{NOPE}  skip\n", 3, "unknown definition NOPE"]
  }.each do |problem, (rules, line, message)|
    it "locates #{problem}" do
      source = "%x other\n%%\n#{rules}%%\nclass Broken < Flexr::Lexer\nend\n"
      expect { Flexr::Source.ruby_source("broken.flexr", source) }.to raise_error(Flexr::CompileError) { |error|
        expect(error.message).to include("broken.flexr:#{line}: #{message}")
      }
    end
  end

  it "reads an empty option list" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lists.flexr")
      specification = "%indentation newline: :NL, indent: :IN, dedent: :OUT, brackets: [ ]\n%%\n\\n  emit :NL\n%%\n" \
                      "class ListLexer < Flexr::Lexer\nend\n"
      File.write(path, specification)
      expect(Flexr::Source.read(path).config.dig(:options, :indentation, :brackets)).to eq([])

      File.write(path, specification.sub("emit", "[after_token: []] emit"))
      expect { Flexr::Source.read(path) }.to raise_error(Flexr::CompileError, /after_token: requires a Symbol or a nonempty Array/)
    end
  end

  it "reports unknown patterns and states without replacing the output" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "lexer.flexr")
      output = File.join(dir, "lexer.rb")
      File.write(output, "previous build")

      { "{WORD}/{COLON}" => "{MISSING}", "<GROUP>[a-z/]+" => "<MISSING>[a-z/]+" }.each do |pattern, invalid|
        File.write(path, source.sub(pattern, invalid))
        errors = StringIO.new
        expect(Flexr::CLI.run(["generate", path, "-o", output], err: errors)).not_to eq(0)
        expect(errors.string).to include("MISSING")
        expect(File.read(output)).to eq("previous build")
      end
    end
  end

  describe "escapes in quoted literals" do
    def quoted_lexer(rules, head: "")
      source = "#{head}%%\n#{rules}\n(?m:.)  emit :OTHER\n%%\nclass QuotedLexer < Flexr::Lexer\nend\n"
      Dir.mktmpdir do |directory|
        path = File.join(directory, "lexer.flexr")
        File.write(path, source)
        scope = Module.new
        scope.module_eval(Flexr::Generator.new(path).generate, path)
        scope.const_get(:QuotedLexer)
      end
    end

    it "gives them the meaning they have in a Ruby string" do
      {
        '"\n\r\t\f\v\a\b\e"' => "\n\r\t\f\v\a\b\e", '"\0\x00\012"' => "\0\x00\012", '"\x41\xC3\xA9"' => "Aé",
        '"\u3042\u{1F600 41}"' => "あ😀A", '"\"\\\."' => '"\\.', '"\e["[0-9]+m' => "\e[31m"
      }.each do |pattern, text|
        expect(quoted_lexer("#{pattern}  emit :HIT").new(text).tokens).to eq([[:HIT, text]]), pattern
      end
    end

    it "accepts them in definitions, keywords, trailing context, and caseless rules" do
      expect(quoted_lexer("{ESC}  emit :HIT", head: "ESC  \"\\e\"|\"\\x00\"\n").new("\e\0").tokens).to eq([[:HIT, "\e"], [:HIT, "\0"]])
      expect(quoted_lexer("[a-z]+  emit :WORD", head: "%keywords WORD \"\\x69f\"\n").new("if").tokens).to eq([[:IF, "if"]])
      expect(quoted_lexer('"a"/"\f"  emit :HIT').new("a\f").tokens).to eq([[:HIT, "a"], [:OTHER, "\f"]])
      expect(quoted_lexer('"\x41\f"  emit :HIT', head: "%option caseless\n").new("a\f").tokens).to eq([[:HIT, "a\f"]])
    end

    it "matches single bytes in binary lexers" do
      lexer = quoted_lexer('"a.\xFF"+"b"  emit :HIT', head: "%encoding BINARY\n")
      expect(lexer.new("a.\xFF\xFFb".b).tokens).to eq([[:HIT, "a.\xFF\xFFb".b]])
      expect(lexer.new("ax\xFFb".b).tokens.map(&:first)).to eq(%i[OTHER OTHER OTHER OTHER])
    end

    it "rejects incomplete escapes and invalid text" do
      { '"\x"' => /invalid \\x escape/, '"\u12"' => /invalid \\u escape/, '"\u{110000}"' => /invalid Unicode codepoint/,
        '"\ud800"' => /invalid Unicode codepoint/, '"\xE9"' => /not valid UTF-8/ }.each do |pattern, message|
        expect { quoted_lexer("#{pattern}  emit :HIT") }.to raise_error(Flexr::CompileError, message), pattern
      end
    end
  end
end
