# frozen_string_literal: true

RSpec.describe "identifier regexp classes" do
  it "recognizes Unicode identifier starts, identifier continuations, and POSIX word characters" do
    patterns = [/\p{XID_Start}/, /\p{XID_Continue}/, /\p{Word}/, /[[:word:]]/]
    samples = ["a", "字", "_", "1", "\u0301", "²", "💡", " "]
    patterns.each do |pattern|
      dfa = Flexr.compile_pattern(pattern)
      samples.each do |input|
        expect(dfa.accept?(input)).to eq(pattern.match?(input)), "#{pattern.inspect} on #{input.inspect}"
      end
    end
  end

  it "includes join controls in the vendored Unicode identifier-continue class" do
    expect(Flexr.compile_pattern(/\p{XID_Continue}/).accept?("\u200c")).to be(true)
  end

  it "uses only ASCII word characters in binary POSIX classes" do
    pattern = /[[:word:]]/n
    dfa = Flexr.compile_pattern(pattern, encoding: Encoding::BINARY)
    (0..255).each do |byte|
      input = byte.chr(Encoding::BINARY)
      expect(dfa.accept?(input)).to eq(pattern.match?(input)), "byte #{byte}"
    end
  end
end
