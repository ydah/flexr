# frozen_string_literal: true

module Flexr
  module Automaton
    # The characters that no match of a DFA starts with, in any left context.
    class StartGaps
      RANGE_LIMIT = 12
      # Control characters that text seldom contains: all but tab, line feed, and carriage return.
      CONTROLS = ([*0x00..0x1f, 0x7f] - [0x09, 0x0a, 0x0d]).freeze
      private_constant :RANGE_LIMIT, :CONTROLS

      def initialize(dfa, encoding:)
        @dfa = dfa
        @starts = dfa.starts&.uniq || [dfa.start]
        @rows = UTF8.rows(encoding)
        @binary = encoding == Encoding::BINARY
      end

      # Returns nil if a match can start with every character.
      def description
        single = (0..(@binary ? 0xff : 0x7f)).reject { |byte| advance(@starts, byte).any? }
        controls, single = single.partition { |byte| CONTROLS.include?(byte) }
        ranges = single.slice_when { |left, right| right != left + 1 }.map { |range| label(range) }
        ranges = ranges.first(RANGE_LIMIT) << "#{ranges.length - RANGE_LIMIT} more ranges" if ranges.length > RANGE_LIMIT + 1
        ranges << (controls == CONTROLS ? "control characters" : "some control characters") if controls.any?
        ranges << multibyte unless @binary
        ranges.compact!
        ranges.join(", ") unless ranges.empty?
      end

      private

      def advance(states, byte) = states.filter_map { |state| @dfa.transition(state, byte) }.uniq

      def label(range)
        first, last = range.minmax.map { |byte| byte.chr.inspect }
        return first if range.one?

        range.length == 2 ? "#{first}, #{last}" : "#{first}..#{last}"
      end

      def multibyte
        return "all non-ASCII characters" if (0xc2..0xf4).none? { |byte| advance(@starts, byte).any? }

        gap = first_gap(@starts, 0, {})
        "some non-ASCII characters, such as #{gap.pack('C*').force_encoding(Encoding::UTF_8).inspect}" if gap
      end

      # The bytes of the first character without a path from the states, or nil.
      def first_gap(states, row, seen)
        return if seen[[states, row]]

        seen[[states, row]] = true
        @rows[row].each_with_index do |following, byte|
          next if following.nil? || (row.zero? && byte < 0x80)

          targets = advance(states, byte)
          return [byte, *shortest_rest(following)] if targets.empty?

          rest = first_gap(targets, following, seen) unless following.zero?
          return [byte, *rest] if rest
        end
        nil
      end

      def shortest_rest(row)
        return [] if row.zero?

        byte = @rows[row].index(&:itself)
        [byte, *shortest_rest(@rows[row][byte])]
      end
    end
  end
end
