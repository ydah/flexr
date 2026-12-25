# frozen_string_literal: true

RSpec.describe "literal regexp syntax" do
  it "treats escaped ASCII punctuation as literals in patterns and sets" do
    punctuation = %q(!"%&',:;<=>@`~_)
    punctuation.each_char do |char|
      ["\\#{char}", "[\\#{char}]"].each do |source|
        native = Regexp.new("\\A(?:#{source})\\z")
        dfa = Flexr.compile_pattern(Regexp.new(source))
        ["", char, "a", char * 2].each do |input|
          expect(dfa.accept?(input)).to eq(native.match?(input)), "#{source.inspect} on #{input.inspect}"
        end
      end
    end
  end

  it "treats non-interval braces literally and supports an omitted lower bound" do
    [
      [/a{word}/, %w[a aword a{word} {word}]],
      [/a{,3}b/, %w[b ab aab aaab aaaab]],
      [/a{1,2}b/, %w[b ab aab aaab]]
    ].each do |pattern, inputs|
      native = Regexp.new("\\A(?:#{pattern.source})\\z", pattern.options)
      dfa = Flexr.compile_pattern(pattern)
      inputs.each do |input|
        expect(dfa.accept?(input)).to eq(native.match?(input)), "#{pattern.inspect} on #{input.inspect}"
      end
    end
  end

  it "repeats a repetition when quantifiers follow each other" do
    inputs = (0..9).map { |count| "y#{'x' * count}z" } + ["yx*z", "yx{2}z", "yxx{2}z", "yx+z"]
    quantifiers = %w[* + ? {0} {2} {3} {1,2} {2,} {,2}]
    quantifiers.product(quantifiers).each do |pair|
      # Ruby reads these pairs as lazy or possessive.
      next if ["*", "+", "?"].include?(pair.first) && ["+", "?"].include?(pair.last)
      next if pair.first.include?(",") && pair.last == "?"

      source = "yx#{pair.join}z"
      native = Regexp.new("\\A(?:y(?:x#{pair.first})#{pair.last}z)\\z")
      dfa = Flexr.compile_pattern(Regexp.new(source))
      inputs.each { |input| expect(dfa.accept?(input)).to eq(native.match?(input)), "#{source} on #{input}" }
    end
  end

  it "keeps escaped spaces and hashes and skips comments in extended mode" do
    inputs = ["a b", "a#b", "a\nb", "ab", "aab", "a\\b", "b", "a", "\t"]
    ["a\\ b", "a\\#b", "a\\\nb", "a # c )\n b", "a(?#c\\)d) + b", "(a| # c\n)b", "a(?#c)", "\\x9(?#c)"].each do |source|
      native = Regexp.new("\\A(?:#{source}\n)\\z", Regexp::EXTENDED)
      dfa = Flexr.compile_pattern(Regexp.new(source, Regexp::EXTENDED))
      expect(inputs.select { |input| dfa.accept?(input) }).to eq(inputs.grep(native)), source.inspect
      expect(inputs.grep(native)).not_to be_empty, source.inspect
    end
  end

  it "applies an inline option up to the end of its group" do
    letters = %w[a b c A B C]
    inputs = (1..3).flat_map { |length| letters.repeated_permutation(length).map(&:join) }
    ["a(?i)b|c", "(a(?i)b)c", "a((?i)b|c)a", "(?i)a(?-i)b|c", "(?i:a(?-i)b|c)a", "((?i))a"].each do |source|
      native = Regexp.new("\\A(?:#{source})\\z")
      dfa = Flexr.compile_pattern(Regexp.new(source))
      expect(inputs.select { |input| dfa.accept?(input) }).to eq(inputs.grep(native)), source
    end
  end

  it "folds the characters without a property in a class that ignores case" do
    # Ruby 3.4 folds properties only in ASCII. Flexr folds as Ruby 4.0 does.
    inputs = RUBY_VERSION < "4.0" ? %w[a A 1 あ] : %w[a A 1 é É あ ǅ ǆ]
    ['[\P{Ll}]', '[^\P{Ll}]', '[\p{^Lu}]', '[^\P{Lt}a]', '[\P{Ll}&&a-z]', '\P{Ll}'].each do |source|
      native = Regexp.new("\\A#{source}\\z", Regexp::IGNORECASE)
      dfa = Flexr.compile_pattern(Regexp.new(source, Regexp::IGNORECASE))
      expect(inputs.select { |input| dfa.accept?(input) }).to eq(inputs.grep(native)), source
    end
  end
end
