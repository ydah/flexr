# frozen_string_literal: true

require "stringio"

RSpec.describe Flexr::Runtime::Buffer do
  # The byte length of the character that Ruby finds at a position, or nil.
  def character_length(bytes, position)
    (1..4).find do |size|
      part = bytes.byteslice(position, size).force_encoding(Encoding::UTF_8)
      part.bytesize == size && part.valid_encoding? && part.length == 1
    end
  end

  it "finds the same UTF-8 characters as Ruby for every first byte" do
    seconds = [0x41, 0x7f, 0x80, 0x8f, 0x90, 0x9f, 0xa0, 0xbf, 0xc0]
    tails = ["", "A", "\x80", "\x80A", "\xBF\x80", "\x80\xBF\x80"].map(&:b)
    inputs = (0..255).flat_map { |first| seconds.flat_map { |second| tails.map { |tail| [first, second].pack("C*") + tail } } }
    failures = inputs.reject do |bytes|
      lengths = bytes.bytesize.times.map { |position| character_length(bytes, position) }
      inside = lengths.each_with_index.flat_map { |length, start| ((start + 1)...(start + (length || 1))).to_a }
      [described_class.new(bytes), described_class.new(StringIO.new(bytes), chunk_size: 1)].all? do |buffer|
        bytes.bytesize.times.all? do |position|
          buffer.valid_utf8_at?(position) == !lengths[position].nil? &&
            buffer.utf8_character_length(position) == (lengths[position] || 1) &&
            buffer.utf8_boundary?(position) == !inside.include?(position)
        end && !buffer.valid_utf8_at?(bytes.bytesize) && buffer.utf8_character_length(bytes.bytesize).zero?
      end
    end
    expect(failures).to eq([])
  end

  it "reads a discarding stream like the bytes of a String" do
    random = Random.new(1)
    200.times do
      bytes = random.bytes(random.rand(1..24))
      buffer = described_class.new(StringIO.new(bytes), chunk_size: random.rand(1..9), retain_input: false)
      discarded = 0
      12.times do
        position = random.rand(discarded..bytes.bytesize)
        size = random.rand(0..6)
        expect(buffer.getbyte(position)).to eq(bytes.getbyte(position))
        expect(buffer.byteslice(position, size)).to eq(bytes.byteslice(position, size))
        expect(buffer.byteslice(position...(position + size))).to eq(bytes.byteslice(position...(position + size)))
        expect(buffer.byteslice(position..(position + size))).to eq(bytes.byteslice(position..(position + size)))
        expect(buffer.byteslice(position)).to eq(bytes.byteslice(position))
        expect(buffer.eof?(position)).to be(position >= bytes.bytesize)
        buffer.discard_before(position)
        discarded = position if position > discarded
        expect([buffer.base_offset, buffer.retained_bytesize]).to eq([discarded, buffer.bytesize - discarded])
        expect(buffer.utf8_boundary?(discarded - 1)).to be(false)
        expect { buffer.byteslice(discarded - 1, 1) }.to raise_error(RangeError, /has been discarded/) if discarded.positive?
      end
      expect(buffer.byteslice(discarded..)).to eq(bytes.byteslice(discarded..))
      expect(buffer).to be_eof_loaded
    end
  end

  it "reads no more of a stream than a call needs" do
    calls = {
      ->(buffer) { buffer.getbyte(2) } => 3, ->(buffer) { buffer.byteslice(1, 2) } => 3, ->(buffer) { buffer.byteslice(1) } => 2,
      ->(buffer) { buffer.byteslice(1...3) } => 3, ->(buffer) { buffer.byteslice(1..3) } => 4, ->(buffer) { buffer.byteslice(1..) } => 6,
      ->(buffer) { buffer.eof?(2) } => 3, ->(buffer) { buffer.utf8_boundary?(2) } => 3, ->(buffer) { buffer.valid_utf8_at?(0) } => 1
    }
    expect(calls.map { |call, _| described_class.new(StringIO.new("abcdef"), chunk_size: 1).tap(&call).bytesize }).to eq(calls.values)
  end
end
