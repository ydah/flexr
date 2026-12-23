# frozen_string_literal: true

RSpec.describe "character classes" do
  characters = [*("\x00".."\x7f"), "é", "É", "\u017f", "\u212a", "字"]

  sources = [
    "[x[b]]", "[[a]b]", "[^[ab]c]", "[a[^b-y]]", "[[:digit:][x]]", "[[a-c]&&[^b]]", "[a-w&&[^c-g]z]",
    "[^a-c&&b-d]", "[a-f&&b-e&&[^c]]", "[[[a-c]&&b-d]x]", "[a-&&-a]", "[]a]", "[^]a]", "[]-a]", "[[]a]b]",
    "[\\w&&[^\\d]]", "[^\\W_]"
  ]
  folded = [
    "[[k]]", "[^[k]]", "[A-C&&a]", "[[:upper:]&&a-c]", "[\\W]", "[^\\W]", "[\\W_]", "[k\\w]", "[\\ws]", "[\\s\\S&&k]"
  ].map { |source| "(?i:#{source})" }

  (sources + folded).each do |source|
    it "matches the characters that Ruby matches with #{source}" do
      regexp = begin
        verbose = $VERBOSE
        $VERBOSE = nil
        Regexp.new(source)
      ensure
        $VERBOSE = verbose
      end
      klass = Class.new(Flexr::Lexer) do
        rule(regexp, emit: :MATCH)
        rule(/./m, emit: :OTHER)
      end

      matched = klass.new(characters.join).tokens.filter_map { |type, text| text if type == :MATCH }
      expect(matched).to eq(characters.grep(regexp))
    end
  end

  it "rejects a range that ends in a nested class" do
    klass = Class.new(Flexr::Lexer) { rule(Regexp.new("[A-[b]]"), emit: :MATCH) }

    expect { klass.compile! }.to raise_error(Flexr::Error, /range cannot end in a nested class/)
  end
end
