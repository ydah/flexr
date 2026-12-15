# frozen_string_literal: true

require "flexr/rspec"
require "json"
require "open3"
require "rbconfig"
require "stringio"

RSpec.describe "lazy quantifiers before fixed-length terminators" do
  # Each alphabet holds the characters of P, X, and T, a line feed where `.` is in X, and one outside character.
  shapes = {
    %r{/\*.*?\*/} => ["/", "*", "\n", "a"],
    %r{/\*.*?\*/}m => ["/", "*", "\n", "a"],
    /".*?"/ => ['"', "\n", "a"],
    /""".*?"""/m => ['"', "\n", "a"],
    /x.*?end/ => %w[x e n d z],
    /a.*?\*\*/ => ["a", "*", "\n", "z"],
    /<.*?(?:ab|ba)/ => %w[< a b z],
    /'.+?'/ => ["'", "\n", "a"],
    /#[^"\n]*?"/ => ["#", '"', "\n", "a"],
    /q.*?ab/i => %w[q a A b B z],
    /「.*?」/ => ["「", "」", "\n", "a"],
    /x.*?["']/ => ["x", '"', "'", "z"],
    /".*?"x/ => ['"', "x", "\n", "z"],
    /a\d+?;/ => %w[a 1 ; z],
    / < .*? > /x => ["<", ">", " ", "a"]
  }

  def ruby_end(reference, input, position = 0)
    match = reference.match(input, position)
    match && (match.end(0) - position)
  end

  def mismatches(alphabet, maximum, &)
    (0..maximum).each_with_object([]) do |length, found|
      alphabet.repeated_permutation(length) do |characters|
        input = characters.join
        found << input unless yield(input)
        return found if found.length >= 3
      end
    end
  end

  shapes.each do |pattern, alphabet|
    it "ends #{pattern.inspect} where Ruby does on every input up to the model length" do
      recognizer = Class.new(Flexr::Lexer) { rule(pattern, emit: :LAZY) }.recognizer
      reference = Regexp.new("\\A(?:#{pattern.source})", pattern.options)
      maximum = alphabet.length > 5 ? 7 : 8

      found = mismatches(alphabet, maximum) do |input|
        expected = reference.match(input)&.[](0)&.bytesize
        recognizer.match(input, 0)&.last == expected
      end
      expect(found).to be_empty
    end
  end

  it "ends a binary lazy repeat at the first terminator byte pair" do
    pattern = /\xFF.*?\xFE\xFD/mn
    recognizer = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      rule(pattern, emit: :LAZY)
    end.recognizer
    reference = Regexp.new("\\A(?:#{pattern.source})", pattern.options)

    found = mismatches(["\xFF".b, "\xFE".b, "\xFD".b, "\n".b], 8) do |input|
      recognizer.match(input, 0)&.last == reference.match(input)&.[](0)&.bytesize
    end
    expect(found).to be_empty
  end

  it "tokenizes random text with Ruby's lazy end at every token start" do
    random = Random.new(2027)
    shapes.each do |pattern, alphabet|
      lexer = Class.new(Flexr::Lexer) do
        rule(pattern, emit: :LAZY)
        rule(/./m, emit: :OTHER)
      end
      reference = Regexp.new("\\G(?:#{pattern.source})", pattern.options)
      pieces = alphabet + ["é", "\u{1F600}", " "]
      60.times do
        input = Array.new(random.rand(48)) { pieces.sample(random: random) }.join
        expected = []
        position = 0
        while position < input.length
          length = ruby_end(reference, input, position)
          expected << [length ? :LAZY : :OTHER, input[position, length || 1]]
          position += length || 1
        end
        expect(lexer.new(input).tokens).to eq(expected), "#{pattern.inspect} on #{input.inspect}"
        streamed = lexer.new(StringIO.new(input), chunk_size: 1).tokens.map { |type, value| [type, value.b] }
        expect(streamed).to eq(expected.map { |type, value| [type, value.b] }), "streamed #{input.inspect}"
      end
    end
  end

  it "accepts the language of the lowering rule from the design" do
    dsl = Flexr::Lexer
    {
      %r{/\*.*?\*/}m => dsl.pattern("/*") + (dsl.pattern(%r{.*\*/}m) & dsl.upto("*/")),
      /""".*?"""/ => dsl.pattern('"""') + (dsl.pattern(/.*"""/) & dsl.upto('"""')),
      /'.+?'/ => dsl.pattern(/'./) + (dsl.pattern(/.*'/) & dsl.upto("'")),
      /<.*?(?:ab|ba)/ => dsl.pattern("<") + (dsl.pattern(/.*(?:ab|ba)/) & dsl.upto(%w[ab ba])),
      /".*?"/ => dsl.pattern('"') + (dsl.pattern(/.*"/) & dsl.upto('"'))
    }.each do |regexp, lowered|
      expect(regexp).to include_language(lowered)
      expect(lowered).to include_language(regexp)
    end
  end

  it "builds the same automaton with subset construction" do
    shapes.each do |pattern, alphabet|
      lexer = Class.new(Flexr::Lexer) { rule(pattern, emit: :LAZY) }
      subset, derivative = %i[subset derivative].map do |construction|
        Flexr::Automaton::Compiler.new(lexer.__flexr_spec, construction: construction).compile.machines.fetch(:initial).dfa
      end
      found = mismatches(alphabet, 5) { |input| subset.accept?(input) == derivative.accept?(input) }
      expect(found).to be_empty, pattern.inspect
    end
  end

  it "returns the same tokens from runtime, generated, and standalone lexers" do
    source = <<~'RUBY'
      %%
      (?m:\/\*.*?\*\/)  emit :COMMENT
      (?m:\"\"\".*?\"\"\")  emit :DOC
      \".*?\"  emit :STRING
      (?m:<!--.*?-->)  emit :MARKUP
      '.+?'  emit :CHAR
      [a-z]+  emit :WORD
      \s+  skip
      (?m:.)  emit :OTHER
      %%
      class LazyModesLexer < Flexr::Lexer
      end
    RUBY
    runner = <<~RUBY
      require "json"
      require "stringio"
      if ARGV.first.end_with?(".flexr")
        require "flexr/source"
        Object.class_eval(Flexr::Source.ruby_source(ARGV.first), ARGV.first)
      else
        load ARGV.first
      end
      outcomes = JSON.parse(ARGV.fetch(1)).flat_map do |input|
        [LazyModesLexer.new(input).tokens, LazyModesLexer.new(StringIO.new(input), chunk_size: 1).tokens].map do |tokens|
          tokens.map { |type, value| [type, value.dup.force_encoding(Encoding::UTF_8)] }
        end
      end
      puts JSON.generate(outcomes)
    RUBY
    random = Random.new(41)
    pieces = ["/*", "*/", '"', '"""', "'", "<!--", "-->", "--", "a", "\n", " ", "é", "*", "/"]
    inputs = ['/* a */ "b" """c"d""" <!-- e -- f --> \'g\' \'\'\'', "/* open", %("x\n")] +
             Array.new(30) { Array.new(random.rand(16)) { pieces.sample(random: random) }.join }

    Dir.mktmpdir do |directory|
      spec = File.join(directory, "lazy.flexr")
      generated = File.join(directory, "lazy.generated.rb")
      standalone = File.join(directory, "lazy.standalone.rb")
      File.binwrite(spec, source)
      Flexr::Generator.new(spec, output: generated).generate
      Flexr::Generator.new(spec, output: standalone, options: { standalone: true }).generate

      outcomes = [spec, generated, standalone].map do |path|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless path == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, path, JSON.generate(inputs))
        expect(status).to be_success, stderr
        JSON.parse(stdout)
      end
      expect(outcomes.uniq.length).to eq(1)
      expect(outcomes.first.first).to eq([
        ["COMMENT", "/* a */"], ["STRING", '"b"'], ["DOC", '"""c"d"""'], ["MARKUP", "<!-- e -- f -->"],
        ["CHAR", "'g'"], ["CHAR", "'''"]
      ])
    end
  end

  it "rejects other shapes with a rewrite that keeps Ruby's lazy end" do
    [/x.*?(?:end|n)/, /".*?"\d+/, /^".*?"/, /".*?"$/, /[ab]x.*?y/, /(?:a|b).*?c/, /a.*?b.*?c/, /\X*?a/,
     /".*?(?:"|)/, /x.+?/, /(?<open>")x*?"/, "a*?*", /(?:".*?")+/, /(a)(?:\1)+?b/].each do |pattern|
      source = pattern.is_a?(Regexp) ? pattern.source : pattern
      expect { Flexr::Regexp::Parser.new(source).parse }.to raise_error(Flexr::UnsupportedRegexpError) do |error|
        expect(error.diagnostic.code).to eq("FLEXR-E014")
        expect(error.diagnostic.help).to include("rule(/x(?:(?!end|n).)*(?:end|n)/)", "keep the action")
      end
    end

    rewritten = Class.new(Flexr::Lexer) { rule(/x(?:(?!end|n).)*(?:end|n)/, emit: :LAZY) }.recognizer
    reference = /\Ax.*?(?:end|n)/
    found = mismatches(%w[x e n d z], 7) do |input|
      rewritten.match(input, 0)&.last == reference.match(input)&.[](0)&.bytesize
    end
    expect(found).to be_empty
  end

  it "rejects lazy quantifiers outside longest-match rule patterns" do
    lexers = [
      ["longest-match backend", Class.new(Flexr::Lexer) do
        backend :firstmatch
        rule(/".*?"/, emit: :STRING)
      end],
      ["trailing context", Class.new(Flexr::Lexer) { rule(/a/, followed_by: /".*?"/, emit: :A) }],
      ["pattern values", Class.new(Flexr::Lexer) { rule(pattern(/".*?"/) + pattern("x"), emit: :A) }],
      ["pattern values", Class.new(Flexr::Lexer) { rule(pattern(regexp: '".*?"'), emit: :A) }]
    ]
    lexers.each do |message, lexer|
      expect { lexer.compile! }.to raise_error(Flexr::UnsupportedRegexpError) do |error|
        expect(error.diagnostic.code).to eq("FLEXR-E014")
        expect(error.message).to include("lazy quantifiers", message)
      end
    end
  end

  it "reports and explains the lowered expression" do
    lexer = Class.new(Flexr::Lexer) { rule(%r{/\*.+?\*/}m, emit: :COMMENT) }
    info = lexer.compile!.diagnostics.find { |diagnostic| diagnostic.code == "FLEXR-I007" }
    expect(info.severity).to eq(:info)
    expect(info.note).to eq("lowered to `/\\*` · `.` · ((`.`* · `\\*/`) ∩ upto(`\\*/`))")

    Dir.mktmpdir do |directory|
      path = File.join(directory, "lazy.flexr")
      File.binwrite(path, "%%\n'.*?'  emit :Q\n%%\nclass LazyExplainLexer < Flexr::Lexer\nend\n")
      out = StringIO.new
      expect(Flexr::CLI.run(["explain", path, "--rule", "0"], out: out, err: StringIO.new)).to eq(0)
      expect(out.string).to include("/'.*?'/ lowered to `'` · ((`.`* · `'`) ∩ upto(`'`))")
    end
  end
end
