# frozen_string_literal: true

RSpec.describe Flexr::Automaton::UTF8 do
  # Whether the rows accept the bytes as complete characters.
  def complete?(bytes)
    rows = described_class.rows(Encoding::UTF_8)
    bytes.reduce(0) { |row, byte| row && rows.fetch(row).fetch(byte) } == 0
  end

  it "accepts exactly the characters that Ruby accepts" do
    edges = [0x00, 0x7f, 0x80, 0x8f, 0x90, 0x9f, 0xa0, 0xbf, 0xc0, 0xff]
    all = (0..255).to_a
    texts = [*all.zip, *all.product(all), *all.product(edges, edges), *all.product(edges, edges, edges)]
    wrong = texts.reject { |bytes| complete?(bytes) == bytes.pack("C*").force_encoding(Encoding::UTF_8).valid_encoding? }
    expect(wrong).to eq([])
    expect(described_class.rows(Encoding::UTF_8).map(&:size)).to eq([256] * 8)
  end

  it "accepts every byte of binary input and no other encoding" do
    expect(described_class.rows(Encoding::BINARY)).to eq([[0] * 256])
    expect(described_class.rows(Encoding::EUC_JP)).to be_nil
  end
end
