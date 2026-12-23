# frozen_string_literal: true

require "flexr/rspec"
require "json"
require "open3"
require "rbconfig"
require "stringio"

RSpec.describe "lazy quantifiers under case-insensitive matching" do
  # Each alphabet mixes the pattern's characters with their one-character cases and multi-character folds.
  # Under /i, Ruby matches `ss` as `ß` but not `[s][s]`, and `[ß]` as `ss`, so single-character classes are deliberate.
  accepted = {
    /x.*?s/i => %w[x s S ſ ß ẞ ﬆ],
    /s.*?"/i => ["s", "ſ", "ß", "ẞ", '"', "\n"],
    /x.*?[s][s]/i => %w[x s S ß ẞ], # rubocop:disable Style/RedundantRegexpCharacterClass
    %r{<s>.*?</s>}mi => ["<", ">", "/", "s", "ß"],
    /k.*?k/i => %w[k K z] + ["\u212A"],
    /x.*?st/ => %w[x s t ﬆ ﬅ],
    /x(?i:.*?q)/ => %w[x q Q ß],
    /x.*?(?-i:[Ssſ][Ssſ])/i => %w[x s S ſ ß ẞ],
    /x(?-i:[ßẞ])*?y/i => %w[x y ß ẞ s],
    /x[^"]*?(?-i:[ﬁ])/i => ["x", '"', "f", "i", "ﬁ"] # rubocop:disable Style/RedundantRegexpCharacterClass
  }

  # Each witness is an input on which Ruby's end differs from the end under one-to-one case folding.
  # The rewrite from the help is checked on the witness characters and `z`, or on the listed pieces.
  rejected = {
    /x.*?ß/i => "xSS",
    /x.*?ẞ/i => "xss",
    /x.*?ss/i => "xßss",
    /x.*?st/i => "xﬆ",
    /x.*?ffi/i => "xﬃ",
    /x.*?i̇/i => "xİ",
    /x.*?ἀι/i => "xᾀ",
    /x.*?(?:ab|ss)/i => "xß",
    /x.*?s s/ix => "xß",
    /x.*?(?i:ss)/ => "xß",
    /x(?i).*?ss/ => "xß",
    /x[ß]*?y/i => "xssy", # rubocop:disable Style/RedundantRegexpCharacterClass
    /x[^"]*?ﬁ/i => "xfi",
    /ß.*?"/i => %(ss"),
    /ss.+?"/i => %(ßa"),
    %r{<style>.*?</style>}mi => ["<style>a</ﬆyle></style>", ["<style>", "</style>", "</ﬆyle>", "</ﬅyle>", "a", "\n"]]
  }

  def ruby_end(pattern, input)
    (@references ||= {})[pattern] ||= Regexp.new("\\A(?:#{pattern.source})", pattern.options)
    @references[pattern].match(input)&.[](0)&.bytesize
  end

  def recognizer(pattern)
    Class.new(Flexr::Lexer) { rule(pattern, emit: :LAZY) }.recognizer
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

  def compile_error(pattern)
    Class.new(Flexr::Lexer) { rule(pattern, emit: :LAZY) }.compile!
    nil
  rescue Flexr::UnsupportedRegexpError => e
    e
  end

  accepted.each do |pattern, alphabet|
    it "ends #{pattern.inspect} where Ruby does on every input up to the model length" do
      matcher = recognizer(pattern)
      maximum = { 4 => 8, 5 => 8, 6 => 7 }.fetch(alphabet.length, 6)

      found = mismatches(alphabet, maximum) { |input| matcher.match(input, 0)&.last == ruby_end(pattern, input) }
      expect(found).to be_empty
    end
  end

  it "ends an ASCII-only fold in a binary lexer where Ruby does" do
    pattern = /x.*?ss/in
    matcher = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      rule(pattern, emit: :LAZY)
    end.recognizer

    found = mismatches(["x".b, "s".b, "S".b, "\xC3".b, "\x9F".b], 8) do |input|
      matcher.match(input, 0)&.last == ruby_end(pattern, input)
    end
    expect(found).to be_empty
  end

  rejected.each do |pattern, (witness, pieces)|
    it "rejects #{pattern.inspect} with a rewrite that agrees with Ruby" do
      error = compile_error(pattern)
      expect(error&.diagnostic&.code).to eq("FLEXR-E014")
      expect(error.message).to include("lazy quantifier where /i can fold one character to several")
      expect(error.diagnostic.help).to include("Ruby's /i also lets", "keep the action")

      rewrite = eval(error.diagnostic.help[/ as rule\((.*)\); keep the action\z/, 1]) # rubocop:disable Security/Eval
      expect(ruby_end(pattern, witness)).not_to eq(ruby_end(rewrite, witness))
      matcher = recognizer(rewrite)
      found = mismatches(pieces || (witness.chars + ["z"]).uniq, 6) do |input|
        matcher.match(input, 0)&.last == ruby_end(rewrite, input)
      end
      expect(found).to be_empty
    end
  end

  it "rejects a /n regexp without non-ASCII bytes in a UTF-8 lexer, where Ruby applies Unicode folds" do
    expect(Regexp.new("\\A(?:x.*?ss)", Regexp::IGNORECASE | Regexp::NOENCODING).match("xß")&.[](0)).to eq("xß")
    expect(compile_error(/x.*?ss/in)&.diagnostic&.code).to eq("FLEXR-E014")
  end

  it "rejects a large class without a rewrite and keeps the shape error first" do
    help = compile_error(/x\p{L}*?y/i).diagnostic.help
    expect(help).to include("list the cases of `\\p{L}` under (?-i:...)")
    expect(help).not_to include(" as rule(")
    expect(compile_error(/x(?:ss.*?")/i).diagnostic.help).to include("write the rule without *?")
    expect(compile_error(/ss.*?(?:"|ab)/i).message).to include("terminators of one length")
  end

  it "leaves regexps without lazy quantifiers on one-to-one case folding" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/ss/i, emit: :SS)
      rule(/ß/i, emit: :SHARP)
      rule(/x[ß]*y/i, emit: :X) # rubocop:disable Style/RedundantRegexpCharacterClass
      rule(%r{<style>[^<]*</style>}i, emit: :STYLE)
    end
    expect(lexer.new("ẞSSxẞy").tokens).to eq([[:SHARP, "ẞ"], [:SS, "SS"], [:X, "xẞy"]])
    expect { lexer.new("ß").tokens }.not_to raise_error
  end

  it "lists the same multi-character folds as the host Ruby" do
    vendored = Flexr::Unicode::VERSION
    newer_host = Gem::Version.new(RbConfig::CONFIG.fetch("UNICODE_VERSION")) > Gem::Version.new(vendored)
    assigned = newer_host ? Regexp.new("\\p{Age=#{vendored.delete_suffix('.0')}}") : //
    host = (0..0x10FFFF).each_with_object({}) do |point, folds|
      next if point.between?(0xD800, 0xDFFF)

      character = [point].pack("U")
      next unless assigned.match?(character)

      folded = character.downcase(:fold).codepoints
      folds[point] = folded if folded.length > 1
    end
    expect(Flexr::Unicode::CaseFold::FULL).to eq(host)
  end

  it "returns Ruby's tokens from runtime, generated, and standalone lexers" do
    rules = [[%r{<s>.*?</s>}mi, "TAG"], [/x.*?(?-i:[Ssſ][Ssſ])/i, "XS"], [/'(.*?)'/i, "QUOTE"], [/./m, "OTHER"]]
    source = <<~'RUBY'
      %%
      (?mi:<s>.*?<\/s>)  emit :TAG
      (?i:x.*?(?-i:[Ssſ][Ssſ]))  emit :XS
      (?i:'(.*?)')  emit :QUOTE
      (?m:.)  emit :OTHER
      %%
      class LazyFoldLexer < Flexr::Lexer
      end
    RUBY
    runner = <<~RUBY
      require "json"
      require "stringio"
      load ARGV.first
      outcomes = JSON.parse(ARGV.fetch(1)).flat_map do |input|
        [LazyFoldLexer.new(input).tokens, LazyFoldLexer.new(StringIO.new(input), chunk_size: 1).tokens].map do |tokens|
          tokens.map { |type, value| [type, value.dup.force_encoding(Encoding::UTF_8)] }
        end
      end
      puts JSON.generate(outcomes)
    RUBY
    random = Random.new(53)
    pieces = ["<s>", "</s>", "</S>", "x", "s", "S", "ss", "ß", "ẞ", "ſ", "'", "\n", "a"]
    inputs = ["<s>ß</S>xaSſ'ß'", "x'ß"] + Array.new(30) { Array.new(random.rand(14)) { pieces.sample(random: random) }.join }
    references = rules.map { |pattern, name| [Regexp.new("\\G(?:#{pattern.source})", pattern.options), name] }
    expected = inputs.flat_map do |input|
      tokens = []
      position = 0
      while position < input.length
        ends = references.map { |reference, _| reference.match(input, position)&.end(0) || position }
        index = ends.index(ends.max)
        tokens << [references[index].last, input[position...ends.max]]
        position = ends.max
      end
      [tokens, tokens]
    end

    Dir.mktmpdir do |directory|
      spec = File.join(directory, "lazy_fold.flexr")
      generated = File.join(directory, "lazy_fold.generated.rb")
      standalone = File.join(directory, "lazy_fold.standalone.rb")
      File.binwrite(spec, source)
      Flexr::Generator.new(spec, output: generated).generate
      Flexr::Generator.new(spec, output: standalone, options: { standalone: true }).generate

      [runtime_file(spec), generated, standalone].each do |path|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless path == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, path, JSON.generate(inputs))
        expect(status).to be_success, stderr
        expect(JSON.parse(stdout)).to eq(expected), path
      end

      File.binwrite(spec, source.sub("(?-i:[Ssſ][Ssſ])", "ss"))
      expect { Flexr::Generator.new(spec, output: generated).generate }.to raise_error(Flexr::UnsupportedRegexpError) do |error|
        expect(error.diagnostic.code).to eq("FLEXR-E014")
      end
    end
  end
end
