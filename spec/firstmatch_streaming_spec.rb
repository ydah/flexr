# frozen_string_literal: true

require "stringio"

RSpec.describe "Firstmatch lexers on input that is read in parts" do
  def lexer(pattern)
    Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(pattern, emit: :P)
      rule(/./m, emit: :OTHER)
    end
  end

  def stream(lexer, input) = lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false)

  it "matches one character as several under /i, as Ruby does" do
    folds = Flexr::Unicode::CaseFold::FULL.flat_map do |point, target|
      [[[point].pack("U"), target.pack("U*")], [target.pack("U*"), [point].pack("U")]]
    end
    folds.push(%w[ß ſs], %w[ß Ss], %w[ß ẞ], %w[ﬅ ﬆ])
    folds.each do |written, input|
      pattern = /#{written}a*c/i
      input += "aac"
      next unless pattern.match(input)&.begin(0)&.zero?

      expect(stream(lexer(pattern), input).tokens).to eq([[:P, input]]), "#{pattern.inspect} on #{input}"
    end
    expect(stream(lexer(/(?i:ß)a*c/), "SSaac").tokens).to eq([[:P, "SSaac"]])
    expect(stream(lexer(/ßa*c/), "ssc").tokens).to eq([[:OTHER, "s"], [:OTHER, "s"], [:OTHER, "c"]])
  end

  it "continues a match whose next characters are in a later part, as for a String" do
    {
      /[0-9]+(?:e[+-]?[0-9]+)?/i => %w[1e+55 1ex 1e+x 12], /select(?: all)?/i => ["SELECT ALL", "Select al", "selec"],
      /a(?:bc)?|ß/i => %w[abc abd ss], /first(?: last)?/i => ["ﬁrﬆ laﬆ", "FIRST LASX", "ﬁrst x"], /(?:a*b?)*c/i => %w[aabbac aab],
      /(?:a|ab)(?:c|bcd)?/i => %w[abcd abce], /(?:a?){2}b$/i => %W[aab\nb aabc], /a.?c?$/i => %W[abc\n a\nc],
      /(?-i:k)k\u{212a}*/i => %w[kKKk KkK], /[^s]st/i => %w[aﬆ ast sst], /a(?=bc)/i => %w[abc abd ABC], /[a-f]+x?/i => %w[abcdefX abg]
    }.each do |pattern, inputs|
      type = lexer(pattern)
      inputs.each { |input| expect(stream(type, input).tokens).to eq(type.new(input).tokens), "#{pattern.inspect} on #{input}" }
    end
  end

  # Each pattern with characters that can start it, and characters that cannot.
  {
    /stb*c/i => %w[ﬆ saé], /éb*c/ => %w[é aあ], /[^\p{L}]b*c/ => ["1、", "aé"], /(?:あ|a)b*c/ => %w[あa bé],
    /sb*c/i => %w[sSſ aéß], /ßb*c/i => %w[ßẞsSſ aあ], /éb*c/i => %w[éÉ sbあ], /[^a-yé]b*c/i => ["zあ😀\u{10ffff}", "b"],
    /\p{Lu}b*c/i => ["AÉaé", "1、"], /\P{L}b*c/i => ["1、", "a"], /[ࠀ-\u{ffff}]b*c/i => ["ࠀあ\u{ffff}", "b߿"]
  }.each do |pattern, (starts, others)|
    it "reads on for #{pattern.inspect} only after a character that can start it" do
      type = lexer(pattern)
      read = lambda do |character|
        source = StringIO.new("#{character}#{'b' * 300}x")
        type.new(source, chunk_size: 1, retain_input: false).next_token
        source.pos
      end
      starts.each_char { |character| expect(read.call(character)).to be > 300, "stopped after #{character}" }
      others.each_char { |character| expect(read.call(character)).to be < 20, "read on after #{character}" }
    end
  end
end
