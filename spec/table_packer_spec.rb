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
end
