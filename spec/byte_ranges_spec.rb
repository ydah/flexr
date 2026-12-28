# frozen_string_literal: true

RSpec.describe "byte ranges of characters" do
  # The code points of a list of byte ranges whose last bytes run through all continuation bytes.
  def interval(ranges)
    ranges.transpose.map { |bytes| bytes.pack("C*").force_encoding(Encoding::UTF_8).ord }
  end

  def scalars(low, high)
    [[low, [high, 0xd7ff].min], [[low, 0xe000].max, high]].select { |first, last| first <= last }
  end

  it "covers each character of a range exactly once and no surrogate" do
    edges = [0, 0x7f, 0x80, 0x7ff, 0x800, 0xfff, 0x1000, 0xcfff, 0xd000, 0xd7ff, 0xd800, 0xdfff, 0xe000, 0xffff, 0x10000, 0x3ffff, 0x40000,
             0xfffff, 0x100000, 0x10ffff]
    points = edges.flat_map { |edge| [edge - 1, edge, edge + 1] }.select { |point| point.between?(0, 0x10ffff) }.uniq.sort
    points.combination(2).to_a.concat(points.map { |point| [point, point] }).each do |low, high|
      next if low == high && low.between?(0xd800, 0xdfff)

      sequences = Flexr::Unicode::Utf8Splitter.split(low, high)
      intervals = sequences.map { |ranges| interval(ranges) }.sort
      sizes = sequences.map { |ranges| ranges.map { |first, last| last - first + 1 }.reduce(:*) }
      joined = intervals.each_with_object([]) do |(first, last), result|
        result.any? && result.last[1] + 1 == first ? result.last[1] = last : result << [first, last]
      end

      expect([low, high, joined]).to eq([low, high, scalars(low, high)])
      expect([low, high, sizes.sum]).to eq([low, high, scalars(low, high).sum { |first, last| last - first + 1 }])
    end
  end

  it "joins neighboring bytes and characters into few ranges" do
    {
      [0x61, 0x7a] => [[[0x61, 0x7a]]], [0xe9, 0xe9] => [[[0xc3, 0xc3], [0xa9, 0xa9]]], [0x80, 0xff] => [[[0xc2, 0xc2], [0x80, 0xbf]], [[0xc3, 0xc3], [0x80, 0xbf]]],
      [0x800, 0xfff] => [[[0xe0, 0xe0], [0xa0, 0xbf], [0x80, 0xbf]]], [0xd800, 0xdfff] => []
    }.each do |(low, high), sequences|
      expect(Flexr::Unicode::Utf8Splitter.split(low, high)).to eq(sequences)
    end
  end

  it "rejects ranges outside Unicode" do
    [[2, 1], [-1, 5], [0, 0x110000]].each do |low, high|
      expect { Flexr::Unicode::Utf8Splitter.split(low, high) }.to raise_error(ArgumentError, "invalid codepoint range")
    end
  end

  it "numbers the bytes that no added range separates" do
    classes = Flexr::Automaton::ByteClassSet.new
    expect(classes.build).to eq([Array.new(256, 0), 1])

    [[0x61, 0x7a], [0x80, 0xfe], [0xff, 0xff], [0, 0]].each { |low, high| classes.add_range(low, high) }
    table, count = classes.build
    expect(table.chunk_while { |first, second| first == second }.map { |chunk| [chunk.first, chunk.size] })
      .to eq([[0, 1], [1, 96], [2, 26], [3, 5], [4, 127], [5, 1]])
    expect(count).to eq(6)
    [[-1, 3], [4, 3], [0, 256], [256, 256]].each do |low, high|
      expect { classes.add_range(low, high) }.to raise_error(ArgumentError, "invalid byte range")
    end
  end
end
