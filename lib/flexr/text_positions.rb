# frozen_string_literal: true

module Flexr
  class TextPositions
    ENCODINGS = %w[utf-8 utf-16 utf-32].freeze

    def initialize(source, encoding)
      @source = source
      @encoding = encoding
      @starts = [0]
      @ends = []
      bytes = source.b
      offset = 0
      while (line_break = bytes.match(/\r\n?|\n/, offset))
        @ends << line_break.begin(0)
        offset = line_break.end(0)
        @starts << offset
      end
      @ends << bytes.bytesize
    end

    def reindex(source, first, last, replacement)
      joins_crlf = replacement.empty? && first.positive? && @source.getbyte(first - 1) == 13 && @source.getbyte(last) == 10
      return self.class.new(source, @encoding) if
        joins_crlf || replacement.match?(/[\r\n]/) || @source.byteslice(first...last).match?(/[\r\n]/)

      updated = dup
      updated.instance_variable_set(:@source, source)
      delta = replacement.bytesize - (last - first)
      return updated if delta.zero?

      line = line_for(first)
      starts = @starts.take(line + 1) + @starts.drop(line + 1).map { |offset| offset + delta }
      ends = @ends.take(line) + @ends.drop(line).map { |offset| offset + delta }
      updated.instance_variable_set(:@starts, starts)
      updated.instance_variable_set(:@ends, ends)
      updated
    end

    def position(offset)
      offset = character_start(offset.clamp(0, @source.bytesize))
      line = line_for(offset)
      [line, units(@starts.fetch(line), [offset, @ends.fetch(line)].min)]
    end

    # Where no rule matches, a lexer reports each byte of a character. Clients cannot address these bytes.
    def character_range(first, last)
      last += 1 while continuation?(last)
      [character_start(first), last]
    end

    def offset(position)
      line = position.fetch("line")
      character = position.fetch("character")
      raise ArgumentError, "line and character must be nonnegative integers" unless line.is_a?(Integer) && line >= 0 && character.is_a?(Integer) && character >= 0

      first = @starts.fetch(line) { raise ArgumentError, "line is outside the document" }
      last = @ends.fetch(line)
      bytes = @source.byteslice(first...last)
      if @encoding == "utf-8" || bytes.ascii_only?
        target = [first + character, last].min
        raise ArgumentError, "position splits a UTF-8 character" if continuation?(target)

        return target
      end

      units_seen = 0
      bytes.each_char do |char|
        return first if units_seen == character

        units_seen += @encoding == "utf-16" && char.bytesize == 4 ? 2 : 1
        raise ArgumentError, "position splits a UTF-16 surrogate pair" if units_seen > character

        first += char.bytesize
      end
      last
    end

    def segments(first, last)
      line = line_for(first)
      while (start = @starts[line]) && start < last
        ending = character_start([last, @ends.fetch(line)].min)
        from = character_start([first, start].max)
        yield line, units(start, from), units(from, ending) if from < ending
        line += 1
      end
    end

    private

    def continuation?(offset)
      byte = @source.getbyte(offset)
      byte && (byte & 0xc0) == 0x80
    end

    def character_start(offset)
      offset -= 1 while offset.positive? && continuation?(offset)
      offset
    end

    def line_for(offset)
      (@starts.bsearch_index { |start| start > offset } || @starts.size) - 1
    end

    def units(first, last)
      return last - first if @encoding == "utf-8" || first == last

      text = @source.byteslice(first...last)
      return text.bytesize if text.ascii_only?
      return text.length if @encoding == "utf-32"

      text.encode(Encoding::UTF_16LE).bytesize / 2
    end
  end
end
