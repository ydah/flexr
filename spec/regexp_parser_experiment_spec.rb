# frozen_string_literal: true

require_relative "../benchmark/regexp_parser_scanner"

RSpec.describe RegexpParserParity::Scanner do
  it "records character positions across absence groups and nested character sets" do
    expect(described_class.scan("😀(?~[[ä]&&[^b]])", nil)).to eq([
      [:literal, :literal, "😀", 0, 1], [:group, :absence, "(?~", 1, 4],
      [:set, :open, "[", 4, 5], [:set, :open, "[", 5, 6],
      [:literal, :literal, "ä", 6, 7], [:set, :close, "]", 7, 8],
      [:set, :intersection, "&&", 8, 10], [:set, :open, "[", 10, 11],
      [:set, :negate, "^", 11, 12], [:literal, :literal, "b", 12, 13],
      [:set, :close, "]", 13, 14], [:set, :close, "]", 14, 15], [:group, :close, ")", 15, 16]
    ])
  end

  it "stops group comments at their first close and uses captures for scanner token names" do
    input = "(?#😀)[[:^digit:]]++"
    expect(described_class.scan(input, nil)).to eq([
      [:group, :comment, "(?#😀)", 0, 5], [:set, :open, "[", 5, 6],
      [:nonposixclass, :digit, "[:^digit:]", 6, 16], [:set, :close, "]", 16, 17],
      [:quantifier, :one_or_more_possessive, "++", 17, 19]
    ])
  end

  it "rejects unknown POSIX classes" do
    expect do
      described_class.scan("[[:^:]]", nil)
    end.to raise_error(RegexpParserParity::Unsupported, "unknown POSIX classes")
  end

  it "uses supplied Unicode aliases and preserves the complete assertion text" do
    expect(described_class.scan('\p{Lu}\P{^Greek}', nil, property_aliases: { "lu" => :uppercase_letter, "greek" => :greek })).to eq([
      [:property, :uppercase_letter, '\p{Lu}', 0, 6],
      [:property, :greek, '\P{^Greek}', 6, 16]
    ])
    expect do
      described_class.scan('\p{unknown}', nil)
    end.to raise_error(RegexpParserParity::Unsupported, "unknown Unicode property alias")
  end

  it "restores extended whitespace after a scoped option group and emits an option switch separately from its close" do
    expect(described_class.scan("(?x:a b)(?-x)c d", nil)).to eq([
      [:group, :options, "(?x:", 0, 4],
      [:literal, :literal, "a", 4, 5],
      [:free_space, :whitespace, " ", 5, 6],
      [:literal, :literal, "b", 6, 7],
      [:group, :close, ")", 7, 8],
      [:group, :options_switch, "(?-x", 8, 12],
      [:group, :close, ")", 12, 13],
      [:literal, :literal, "c d", 13, 16]
    ])
  end

  it "separates numeric references, relative group calls, and combined control escapes" do
    expect(described_class.scan('(a)\1\g<-1>\c\M-B', nil).drop(3)).to eq([
      [:backref, :number, '\1', 3, 5],
      [:backref, :number_rel_call_ab, '\g<-1>', 5, 11],
      [:escape, :control, '\c\M-B', 11, 17]
    ])
    expect do
      described_class.scan('\c\M-', nil)
    end.to raise_error(RegexpParserParity::Unsupported, "incomplete control or meta escape")
  end

  it "marks alternation at a conditional's own level and counts nested group offsets" do
    expect(described_class.scan("(a)(?(1)(b|c)|d)", nil).drop(3)).to eq([
      [:conditional, :open, "(?", 3, 5],
      [:conditional, :condition_open, "(", 5, 6],
      [:conditional, :condition, "1", 6, 7],
      [:conditional, :condition_close, ")", 7, 8],
      [:group, :capture, "(", 8, 9],
      [:literal, :literal, "b", 9, 10],
      [:meta, :alternation, "|", 10, 11],
      [:literal, :literal, "c", 11, 12],
      [:group, :close, ")", 12, 13],
      [:conditional, :separator, "|", 13, 14],
      [:literal, :literal, "d", 14, 15],
      [:conditional, :close, ")", 15, 16]
    ])
  end
end
