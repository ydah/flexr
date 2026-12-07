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
      scope.module_eval(File.read(output), output)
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
      expect(errors.string).to include("fix supports Ruby DSL files only")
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
    scope = Module.new
    scope.module_eval(Flexr::Source.ruby_source("signs.flexr", rules))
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
      scope = Module.new
      scope.module_eval(generated, path)
      expect(scope::Letters.new("猫42").tokens).to eq([[:LETTERS, "猫"], [:DIGITS, "42"]])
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
end
