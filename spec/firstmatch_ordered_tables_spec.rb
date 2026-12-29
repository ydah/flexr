# frozen_string_literal: true

require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"
require "flexr/generator"
require "flexr/automaton/ordered_dfa"

RSpec.describe "Generated firstmatch lexers with tables in rule order" do
  def generate(name, rules, options: {})
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, "%backend firstmatch\n%s S\n%%\n#{rules}\n%%\nclass #{name} < Flexr::Lexer\nend\n")
      scope = Module.new
      scope.module_eval(Flexr::Generator.new(path, options: options).generate, path)
      scope.const_get(name)
    end
  end

  it "keeps the rule order and the order inside each rule" do
    lexer = generate("OrderedRules", <<~RULES)
      if            emit :IF
      (?:a|ab)c?    emit :A
      [a-z]+        emit :WORD
      "é"+          emit :E
      <S>[0-9]+     begin_state(:initial); emit(:IN_S)
      [0-9]         begin_state(:S); emit(:DIGIT)
      [ ]+          skip
    RULES
    input = "ifx abc xab éé 1234 5"
    expected = [[:IF, "if"], [:WORD, "x"], [:A, "a"], [:WORD, "bc"], [:WORD, "xab"], [:E, "éé"], [:DIGIT, "1"],
                [:IN_S, "234"], [:DIGIT, "5"]]

    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens).to eq(expected)
    scanner = lexer.new(input)
    expect(Array.new(10) { scanner.next_token }).to eq([*expected, nil])
  end

  it "checks ^ and $ before it drops later rules" do
    lexer = generate("OrderedAnchors", <<~RULES)
      ^#         emit :HEAD
      a$         emit :LAST
      a\\nb       emit :NEVER
      a.         emit :PAIR
      (?m:.)     emit :OTHER
    RULES
    input = "#ab#\n#a\nb a"
    expected = [[:HEAD, "#"], [:PAIR, "ab"], [:OTHER, "#"], [:OTHER, "\n"], [:HEAD, "#"], [:LAST, "a"], [:OTHER, "\n"],
                [:OTHER, "b"], [:OTHER, " "], [:LAST, "a"]]

    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens).to eq(expected)
    scanner = lexer.new(input)
    expect(Array.new(11) { scanner.next_token }).to eq([*expected, nil])
  end

  it "still tries later rules for expected tokens" do
    lexer = generate("OrderedExpectation", "a  emit :A\na[xy]|z  emit :LONG\n[a-z]+  emit :WORD")

    expect(lexer.new("axb").tokens).to eq([[:A, "a"], [:WORD, "xb"]])
    expect(lexer.new("axb").next_token(expect: [:LONG])).to eq([:LONG, "ax"])
    expect(lexer.new("axb").next_token(expect: [:WORD])).to eq([:WORD, "axb"])
  end

  it "uses the tables of a rule that matches one character as several unless the input has such a character" do
    lexer = generate("OrderedFolds", "(?i:first)  emit :FIRST\n(?i:off?)  emit :OFF\n[a-z]+  emit :WORD\n(?m:.)  emit :OTHER")
    plain = "First offs é firs OF " * 10
    folds = "ﬁrﬆ oﬀ FIRSTﬅ firﬅ "
    kinds = { "First" => :FIRST, "off" => :OFF, "OF" => :OFF, "s" => :WORD, "firs" => :WORD, " " => :OTHER, "é" => :OTHER,
              "ﬁrﬆ" => :FIRST, "o" => :WORD, "ﬀ" => :OTHER, "FIRST" => :FIRST, "ﬅ" => :OTHER, "firﬅ" => :FIRST }
    expected = ->(input) { input.scan(/(?i:first|off?)|[a-z]+|./m).map { |text| [kinds.fetch(text), text] } }

    [plain, folds, plain + folds].each do |input|
      tokens = expected.call(input)
      expect(lexer.new(input).tokens).to eq(tokens)
      expect(lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens).to eq(tokens)
      scanner = lexer.new(input)
      expect(Array.new(tokens.length + 1) { scanner.next_token }).to eq([*tokens, nil])
    end
    expect(lexer.new(plain).__send__(:__flexr_generated_token_batch)).to eq(expected.call(plain))
    expect(lexer.new(plain + folds).__send__(:__flexr_generated_token_batch)).to be_nil
  end

  it "limits the size of tokens, not of the text that a longer attempt reads" do
    lexer = generate("OrderedLimit", "a+b  emit :LONG\na  emit :A")

    expect(lexer.new("aaaa", max_token_size: 2).tokens).to eq([[:A, "a"]] * 4)
    expect { lexer.new("aaab", max_token_size: 2).tokens }.to raise_error(Flexr::Runtime::TokenTooLargeError)
  end

  it "builds tables only for rules that need no other check" do
    build = lambda do |*patterns, **options|
      lexer = Class.new(Flexr::Lexer) do
        backend :firstmatch
        patterns.each { |pattern| rule(pattern, emit: :A, **options) }
      end
      compiled = Flexr::Automaton::Compiler.new(lexer.__flexr_spec, retain_firstmatch_order: true).compile
      Flexr::Automaton::OrderedDFA.build(compiled.rules)
    end

    expect(build.call(/if/, /[a-z]+/).states).to eq(4)
    expect(build.call(/a|ab/).accepts.flatten.length).to eq(1)
    expect(build.call(/b/, /^a/).starts.uniq.length).to eq(2)
    expect(build.call(/b/, /a$/).accepts.flatten.count(&:end_anchor)).to eq(1)
    expect(build.call(/if/i, /[a-z]+/)).not_to be_nil
    expect(build.call(/first/i, /[a-z]+/)).not_to be_nil
    # Ruby's /i matches the input ss for this pattern.
    expect(build.call(/b/, /ß/i)).to be_nil
    [/a\b/, /a(?!b)/, /(?:a$|b)c?/, /\p{Greek}$/].each { |pattern| expect(build.call(/b/, pattern)).to be_nil }
    expect(build.call(/a/, followed_by: "b")).to be_nil
    expect(build.call(/a/, after_token: :A)).to be_nil
    expect(build.call(/[ab]*a[ab]{12}c/)).to be_nil
  end

  it "scans line anchors with the same tables in a standalone lexer" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      output = File.join(directory, "lexer.rb")
      rules = "^a  emit :HEAD\na$  emit :LAST\n[a-z]+  emit :WORD\n[ \\n]+  skip"
      File.write(path, "%backend firstmatch\n%%\n#{rules}\n%%\nclass StandaloneOrdered < Flexr::Lexer\nend\n")
      expect(Flexr::Generator.new(path, output: output, options: { standalone: true }).generate).to include("def __flexr_generated_next_token")
      program = 'load ARGV.fetch(0); print StandaloneOrdered.new("a a ab\na b a\n").tokens.map(&:first).join(" ")'
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-e", program, output)
      expect(status).to be_success, stderr
      expect(stdout).to eq("HEAD WORD WORD HEAD WORD LAST")
    end
  end
end
