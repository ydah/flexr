# frozen_string_literal: true

module Flexr
  module Unicode
    module Utf8Splitter
      CONTINUATION = [0x80, 0xbf].freeze
      # First and last code point, continuation bytes, and lead byte without the bits of the code point.
      SEGMENTS = [
        [0, 0x7f, 0, 0], [0x80, 0x7ff, 1, 0xc0], [0x800, 0xd7ff, 2, 0xe0], [0xe000, 0xffff, 2, 0xe0], [0x10000, 0x10ffff, 3, 0xf0]
      ].freeze
      private_constant :CONTINUATION, :SEGMENTS

      module_function

      def split(lo, hi)
        raise ArgumentError, "invalid codepoint range" if lo > hi || lo.negative? || hi > 0x10ffff

        SEGMENTS.each_with_object([]) do |(min, max, rest, lead), output|
          lower = [lo, min].max
          upper = [hi, max].min
          walk(lower, upper, rest, lead, [], output) if lower <= upper
        end
      end

      # Appends the byte ranges for the values lo..hi, whose bytes are `base` plus six bits each.
      def walk(lo, hi, rest, base, prefix, output)
        shift = 6 * rest
        mask = (1 << shift) - 1
        whole = lo.nobits?(mask) && hi.allbits?(mask)
        if rest.zero? || (whole && prefix.any?)
          output << [*prefix, [base + (lo >> shift), base + (hi >> shift)], *Array.new(rest) { CONTINUATION }]
          return
        end

        (lo >> shift).upto(hi >> shift) do |digit|
          start = digit << shift
          walk([lo - start, 0].max, [hi - start, mask].min, rest - 1, 0x80, [*prefix, [base + digit, base + digit]], output)
        end
      end
      private_class_method :walk
    end
  end
end
