# frozen_string_literal: true

require "flexr/export/guard"

RSpec.describe Flexr::Export::Guard do
  def dfa(*patterns)
    lexer = Class.new(Flexr::Lexer) { patterns.each_with_index { |pattern, index| rule(pattern, emit: :"T#{index}") } }
    lexer.compile!.machines.fetch(:initial).dfa
  end

  it "forbids exactly the characters that continue a match" do
    ranges = [
      [0x24, 0x24], [0x61, 0x7a], [0x7f, 0x81], [0xbf, 0xc1], [0xe9, 0xe9], [0x3f0, 0x410], [0x7fe, 0x802], [0xffd, 0x1002],
      [0x3042, 0x3096], [0xd7ff, 0xd7ff], [0xe000, 0xe001], [0xfffe, 0x10002], [0x1f600, 0x1f64f], [0x10fffe, 0x10ffff]
    ]
    text = ranges.map { |first, last| "#{[first].pack('U')}-#{[last].pack('U')}" }.join
    automaton = dfa(/if/, /[a-z][#{text}]*/)
    expect(described_class.after(automaton, "if ", 0, 2)).to eq(ranges)
    expect(described_class.after(automaton, " if".b, 1, 2)).to eq(ranges)
    expect(described_class.after(automaton, "if", 0, 1)).to eq(ranges)
    expect(described_class.after(automaton, "!", 0, 1)).to eq([])
  end

  it "needs one character that ends a match, not one that leads to a longer one" do
    expect(described_class.after(dfa(/a(?:bc|d)?/), "a", 0, 1)).to eq([[0x64, 0x64]])
  end

  it "reads the automaton of the start of a line only there" do
    automaton = dfa(/(?<=^|b)#[0-9]?/, /#x?/)
    digits = [[0x30, 0x39], [0x78, 0x78]]
    expect(described_class.after(automaton, "#\n#a#", 0, 1)).to eq(digits)
    expect(described_class.after(automaton, "#\n#a#", 2, 1)).to eq(digits)
    expect(described_class.after(automaton, "#\n#a#", 4, 1)).to eq(digits.drop(1))
  end

  it "knows the characters that /i matches with an ASCII letter" do
    expect(%W[skip \u017fkip s\u212ap é].map { |text| described_class.fold?(text.b) }).to eq([false, true, true, false])
  end
end
