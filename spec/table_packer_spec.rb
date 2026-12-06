# frozen_string_literal: true

RSpec.describe Flexr::Codegen::TablePacker do
  it "places each row at its first available offset" do
    rows = [
      [nil, 9, nil, nil, nil],
      [0, 2, nil, nil, nil],
      [4, nil, nil, nil, 5],
      [nil, nil, nil, nil, nil],
      [8, 6, nil, nil, nil],
      []
    ]

    expect(described_class.pack(rows)).to eq(
      base: [0, 2, 0, 0, 5, 0],
      default: [nil, nil, nil, nil, nil, nil],
      next: [4, 9, 0, 2, 5, 8, 6],
      check: [2, 0, 1, 1, 2, 4, 4]
    )
  end

  it "encodes 16-bit tables when every value fits and 32-bit tables otherwise" do
    small = described_class.pack([[nil, 1], [1, nil]], compression: :full)
    large = described_class.pack([[nil, 40_000], [1, nil]])

    expect(described_class.encode(small)).to include(encoding: :base64, bits: 16, fallback: kind_of(String))
    expect(described_class.encode(large)).to include(bits: 32)
    [small, large].each do |packed|
      expect(Flexr::Generated.decode_table(described_class.encode(packed))).to eq(packed.to_h)
    end
  end

  it "encodes the flattened direct table once and keeps -1 for dead transitions" do
    direct = { nxt: [-1, 1, 1, -1].freeze, classes: 2 }
    encoded = described_class.encode_direct(direct)

    expect(encoded.keys).to eq(%i[encoding bits nxt classes])
    expect(Flexr::Generated.decode_table(encoded)).to eq(direct)
    expect(Flexr::Generated.decode_table(direct)).to equal(direct)
  end
end
