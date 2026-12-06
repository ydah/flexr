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
end
