# frozen_string_literal: true

module Flexr
  module Runtime
    # Captures of a matched body from the rule's tagged DFA, for regexps that Ruby could take exponential time to match.
    class TaggedCaptures
      def self.read(match, buffer)
        rule = match.rule
        program = rule.tagged_capture_programs&.[](rule.capture_patterns.index(match.capture))
        return unless program

        subject = buffer.byteslice(match.start_pos, match.end_pos - match.start_pos).b
        ranges = ranges(program, subject)
        return unless ranges

        binary = match.capture.options.anybits?(::Regexp::NOENCODING)
        new(ranges, subject, binary ? Encoding::BINARY : program.encoding)
      end

      def self.ranges(program, subject)
        return { program.whole_capture => 0...subject.bytesize } if program.whole_capture

        cursor = program.cursor
        cursor.capture_ranges(subject.bytesize) if
          subject.each_byte.with_index.all? { |byte, position| cursor.advance(byte, position) }
      end
      private_class_method :ranges

      def initialize(ranges, subject, encoding)
        @ranges = ranges
        @subject = subject
        @encoding = encoding
      end

      def byteoffset(name)
        return [0, @subject.bytesize] if name.is_a?(Integer) && name.zero?

        range = @ranges.fetch(name.to_s) { raise IndexError, "unknown capture #{name.inspect}" }
        [range&.begin, range&.end]
      end

      def named_captures(symbolize_names: false)
        @ranges.to_h do |name, range|
          value = @subject.byteslice(range).force_encoding(@encoding) if range
          [symbolize_names ? name.to_sym : name, value]
        end
      end
    end
  end
end
