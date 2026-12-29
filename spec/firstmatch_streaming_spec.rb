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

  # Each pattern with characters that can start it, and characters that cannot.
  {
    /éb*c/ => %w[é aあ], /[^\p{L}]b*c/ => ["1、", "aé"], /(?:あ|a)b*c/ => %w[あa bé],
    /sb*c/i => %w[sSſß aé], /ßb*c/i => %w[ßẞsSſ aあ], /éb*c/i => %w[éÉ sbあ], /[^a-yé]b*c/i => ["zあ😀\u{10ffff}", "b"],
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
