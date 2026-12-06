# frozen_string_literal: true

require_relative "../../flexr/text_positions"

module RubyLsp
  module Flexr
    class Ranges
      def initialize(source, encoding)
        kind = case encoding
        when Encoding::UTF_8 then "utf-8"
        when Encoding::UTF_16LE then "utf-16"
        else "utf-32"
        end
        @positions = ::Flexr::TextPositions.new(source, kind)
      end

      def location(location)
        range(location.start_offset, location.end_offset)
      end

      def range(first, last)
        Interface::Range.new(start: position(first), end: position(last))
      end

      private

      def position(offset)
        line, character = @positions.position(offset)
        Interface::Position.new(line: line, character: character)
      end
    end
  end
end
