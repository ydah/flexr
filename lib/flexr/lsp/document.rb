# frozen_string_literal: true

require_relative "../text_positions"

module Flexr
  module LSP
    class Document
      attr_reader :version, :failure

      def initialize(lexer, document, encoding, mapping, pure_actions:)
        @lexer = lexer
        @encoding = encoding
        @mapping = mapping
        @version = document.fetch("version")
        raise ArgumentError, "document version must be an integer" unless @version.is_a?(Integer)
        @options = { error_mode: :token, pure_actions: pure_actions, filename: document.fetch("uri") }
        @serial = 0
        replace(document.fetch("text"))
      end

      def change(changes, version)
        changed = dup
        changes.each { |edit| changed.apply(edit) }
        changed.instance_variable_set(:@version, version)
        changed
      end

      def apply(change)
        text = change.fetch("text")
        return replace(text) unless (range = change["range"])

        first, last = byte_range(range)
        input = @input.byteslice(0, first) + text + @input.byteslice(last..)
        positions = @positions.reindex(input, first, last, text)
        return replace(input, positions) unless @snapshot

        load(input, positions) { @snapshot.relex(Runtime::Edit.new(start_byte: first, end_byte: last, replacement: text)) }
      end

      def full
        @delivered = [@serial.to_s, @data]
        { resultId: @delivered[0], data: @data }
      end

      def delta(previous_id)
        return full unless @delivered && @delivered[0] == previous_id

        old = @delivered[1]
        edits = if old.equal?(@data)
          []
        elsif old.equal?(@previous_data)
          @last_edits
        else
          diff(old, @data)
        end
        @delivered = [@serial.to_s, @data]
        { resultId: @delivered[0], edits: edits }
      end

      def range(range)
        first, last = byte_range(range)
        data, = encode(@snapshot.tokens, @positions, 0, 0, 0, clip: first...last)
        { data: data }
      end

      def diagnostics
        return [] if @errors.empty?

        errors = @errors.map { |index| @snapshot.tokens[index].location }
        errors = errors.uniq { |location| @positions.character_range(location.byte_begin, location.byte_end) }
        detail = @snapshot.lex_error_from(@errors.first) if @options.fetch(:pure_actions) ||
          @lexer.__flexr_spec.rules.all? { |rule| rule.emit? || rule.skip? }
        errors.map do |location|
          error = detail&.byte_pos == location.byte_begin ? detail : nil
          diagnostic(location.byte_begin, location.byte_end, error)
        end
      end

      private

      def replace(input, positions = TextPositions.new(input, @encoding))
        load(input, positions) { Runtime::PositionedIncremental.new(@lexer, input, **@options) }
      end

      # An action can raise on text that is still being typed. Keep that text, because the next edit applies to it.
      def load(input, positions)
        snapshot = yield
      rescue StandardError => e
        @failure = e
        @snapshot = nil
        @errors = []
        @input = input
        @positions = positions
      else
        @failure = nil
        @input = input
        update(snapshot, positions) unless snapshot.equal?(@snapshot)
      end

      def update(snapshot, positions)
        new_tokens = snapshot.tokens
        if @snapshot && snapshot.reused_tokens
          prefix, suffix = snapshot.reused_tokens
          finish = new_tokens.size - suffix
          ending = changed_end(new_tokens, positions, finish)
          old_ending = @snapshot.tokens.size - suffix + ending - finish
          start_offset, end_offset = @starts.values_at(prefix, old_ending)
          line, column = previous_position(prefix)
          changed = new_tokens[prefix...ending]
          data, starts = encode(changed, positions, line, column, start_offset)
          # Reading every token would move each one after the edit to its new position.
          @errors = @errors.take_while { |index| index < prefix } + error_indexes(changed, prefix) +
            @errors.drop_while { |index| index < old_ending }.map { |index| index + ending - old_ending }
          @previous_data = @data
          @last_edits = [{ start: start_offset, deleteCount: end_offset - start_offset, data: data }]
          @data = @data.take(start_offset) + data + @data.drop(end_offset)
          offset = data.size - (end_offset - start_offset)
          if offset != 0 || starts != @starts[prefix...old_ending]
            tail = @starts.drop(old_ending)
            tail.map! { |index| index + offset } unless offset.zero?
            @starts = @starts.take(prefix) + starts + tail
          end
        else
          @data, @starts = encode(new_tokens, positions, 0, 0, 0)
          @starts << @data.size
          @errors = error_indexes(new_tokens, 0)
          @previous_data = nil
          @last_edits = nil
        end
        @snapshot = snapshot
        @positions = positions
        @serial += 1
      end

      def changed_end(tokens, positions, ending)
        return ending if ending == tokens.size

        line = nil
        # Relative encoding rejoins after encoding the first visible token on a later line.
        while ending < tokens.size
          token = tokens[ending]
          ending += 1
          first = first_position(token)
          next unless first

          current = positions.position(first).first
          line ||= current
          next unless current > line

          visible = false
          each_segment(token, positions, nil) { visible = true }
          return ending if visible
        end
        ending
      end

      def previous_position(prefix)
        (prefix - 1).downto(0) do |index|
          next if @starts[index] == @starts[index + 1]

          line = column = 0
          each_segment(@snapshot.tokens[index], @positions, nil) do |row, start, *|
            line = row
            column = start
          end
          return [line, column]
        end
        [0, 0]
      end

      def encode(tokens, positions, line, column, offset, clip: nil)
        data = []
        starts = tokens.map do |token|
          at = offset + data.size
          each_segment(token, positions, clip) do |row, start, length, type|
            delta_line = row - line
            data.push(delta_line, delta_line.zero? ? start - column : start, length, type, 0)
            line = row
            column = start
          end
          at
        end
        [data, starts]
      end

      def each_segment(token, positions, clip, &)
        return unless token.is_a?(Runtime::Token)

        token.leading_trivia.each { |part| part_segments(part, positions, clip, &) }
        part_segments(token, positions, clip, &)
      end

      def part_segments(token, positions, clip)
        type = lookup(token)
        location = token.location
        return if type.nil? || !location

        first = location.byte_begin
        last = location.byte_end
        if clip
          first = [first, clip.begin].max
          last = [last, clip.end].min
        end
        return if first >= last

        positions.segments(first, last) { |row, start, size| yield row, start, size, type }
      end

      def first_position(token)
        return unless token.is_a?(Runtime::Token)

        (token.leading_trivia.first || token).location&.byte_begin
      end

      def error_indexes(tokens, first)
        tokens.each_with_index.filter_map do |token, index|
          first + index if token.is_a?(Runtime::Token) && token.type == :error && token.location
        end
      end

      def lookup(token)
        @mapping.fetch("channels")[token.channel] || @mapping.fetch("tokens")[token.type]
      end

      def diff(old, current)
        limit = [old.size, current.size].min
        start = 0
        start += 1 while start < limit && old[start] == current[start]
        tail = 0
        tail += 1 while tail < limit - start && old[-tail - 1] == current[-tail - 1]
        return [] if old.size == current.size && start == limit

        [{ start: start, deleteCount: old.size - start - tail, data: current[start...(current.size - tail)] }]
      end

      def byte_range(range)
        first = @positions.offset(range.fetch("start"))
        last = @positions.offset(range.fetch("end"))
        raise ArgumentError, "range end precedes range start" if last < first

        [first, last]
      end

      def diagnostic(first, last, error)
        bytes = last - first
        first, last = @positions.character_range(first, last)
        character = @snapshot.input.byteslice(first...last) if last - first > bytes
        start_line, start_character = @positions.position(first)
        end_line, end_character = @positions.position(last)
        result = {
          range: { start: { line: start_line, character: start_character },
                   end: { line: end_line, character: end_character } },
          source: "flexr", severity: 1, message: character ? "unexpected input #{character.inspect}" : error&.message || "unrecognized input"
        }
        result[:code] = error.diagnostic.code if error&.diagnostic
        if (continuation = error&.continuation)
          result[:data] = { expectedBytes: continuation.expected_bytes, suffix: continuation.suffix&.bytes, eof: continuation.eof }
        end
        result
      end
    end
  end
end
