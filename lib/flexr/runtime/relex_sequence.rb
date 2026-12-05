# frozen_string_literal: true

module Flexr
  module Runtime
    class RelexSequence
      include Enumerable

      Offset = Data.define(:bytes, :lines, :columns, :token_index, :read_end) do
        def followed_by(other)
          columns_by_line = columns.dup
          other.columns.each do |line, delta|
            origin = line - lines
            columns_by_line[origin] = columns_by_line.fetch(origin, 0) + delta
          end
          self.class.new(bytes + other.bytes, lines + other.lines, columns_by_line.freeze,
                         token_index + other.token_index, [read_end + other.bytes, other.read_end].max)
        end

        def move_token(token)
          return token unless token.is_a?(Token)

          location = token.location
          changes = {}
          if location
            first_column = columns.fetch(location.line_begin, 0)
            last_column = columns.fetch(location.line_end, 0)
            unless bytes.zero? && lines.zero? && first_column.zero? && last_column.zero?
              changes[:location] = location.with(
                byte_begin: location.byte_begin + bytes, byte_end: location.byte_end + bytes,
                line_begin: location.line_begin + lines, line_end: location.line_end + lines,
                column_begin: location.column_begin + first_column, column_end: location.column_end + last_column
              )
            end
          end
          unless token.leading_trivia.empty?
            trivia = token.leading_trivia.map { |item| move_token(item) }
            changes[:leading_trivia] = trivia unless trivia == token.leading_trivia
          end
          changes.empty? ? token : token.with(**changes)
        end

        def move_entry(entry)
          boundary = entry.boundary
          moved = boundary.with(position: boundary.position + bytes, line: boundary.line + lines,
                                column: boundary.column + columns.fetch(boundary.line, 0))
          entry.class.new(moved, entry.token_index + token_index, [read_end, entry.read_end + bytes].max)
        end
      end
      Part = Data.define(:array, :first, :length, :offset)
      private_constant :Part

      def initialize(mover, parts = [])
        @mover = mover
        @parts = parts
        @ends = []
        @pending = []
        parts.each { |part| @ends << ((@ends.last || 0) + part.length) }
      end

      def size
        (@ends.last || 0) + @pending.size
      end

      def empty? = size.zero?

      def <<(value)
        @pending << value
        self
      end

      def last
        return unless size.positive?

        fetch(size - 1)
      end

      def fetch(index)
        raise IndexError, "index #{index} outside relex sequence" unless index.between?(0, size - 1)

        part_index = @ends.bsearch_index { |ending| ending > index }
        return @pending.fetch(index - (@ends.last || 0)) unless part_index

        part = @parts.fetch(part_index)
        relative = index - (part_index.zero? ? 0 : @ends[part_index - 1])
        value = part.array.fetch(part.first + relative)
        part.offset ? part.offset.public_send(@mover, value) : value
      end

      def [](index)
        if index.is_a?(Range)
          ending = index.exclude_end? ? index.end : index.end + 1
          slice(index.begin, ending - index.begin)
        elsif index.between?(0, size - 1)
          fetch(index)
        end
      end

      def each(&)
        return enum_for(__method__) unless block_given?

        @parts.each do |part|
          ending = part.first + part.length
          (part.first...ending).each do |index|
            value = part.array.fetch(index)
            yield(part.offset ? part.offset.public_send(@mover, value) : value)
          end
        end
        @pending.each(&)
        self
      end

      def bsearch_index(&block)
        (0...size).bsearch { |index| block.call(fetch(index)) }
      end

      def take(count) = slice(0, count)

      def drop(count) = slice(count, size - count)

      def concat(other)
        seal_pending
        other.parts.each do |part|
          @parts << part
          @ends << ((@ends.last || 0) + part.length)
        end
        self
      end

      def shifted(offset)
        seal_pending
        self.class.new(@mover, @parts.map do |part|
          moved = part.offset ? part.offset.followed_by(offset) : offset
          part.with(offset: moved)
        end)
      end

      def freeze
        seal_pending
        @pending.freeze
        @parts.freeze
        @ends.freeze
        super
      end

      protected

      attr_reader :parts

      private

      def seal_pending
        return if @pending.empty?

        @parts << Part.new(@pending.freeze, 0, @pending.size, nil)
        @ends << size
        @pending = []
      end

      def slice(first, length)
        parts = []
        if length.positive?
          ending = first + length
          base = 0
          @parts.each_with_index do |part, index|
            part_end = @ends.fetch(index)
            left = [first, base].max
            right = [ending, part_end].min
            parts << part.with(first: part.first + left - base, length: right - left) if left < right
            break if part_end >= ending

            base = part_end
          end
        end
        self.class.new(@mover, parts)
      end
    end
  end
end
