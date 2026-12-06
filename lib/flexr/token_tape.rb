# frozen_string_literal: true

module Flexr
  class TokenTape
    include Enumerable

    LF = -"\n"

    def self.scan(lexer_class, input, channels:, filename:)
      raise ArgumentError, "channels must be :default or :all" unless %i[default all].include?(channels)
      raise ArgumentError, "push input cannot produce a token tape" if input.is_a?(Runtime::Push::Source)

      lexer = lexer_class.new(input, filename: filename)
      config = lexer_class.__flexr_config
      types = lexer_class.token_types
      if FastScan.eligible?(lexer_class, lexer.buffer.scan_source)
        rows = lexer.extend(FastScan).tape_rows(types)
      else
        rows, types, metadata = lexer.extend(Capture).__flexr_capture_tape(types, channels)
      end
      new(rows, types, lexer.buffer.source, filename, config, **(metadata || {}))
    end

    def self.types(lexer_class)
      rules = lexer_class.__flexr_rules.flat_map do |rule|
        rule.emit? ? [rule.action[1]] : (rule.emits || [])
      end
      config = lexer_class.__flexr_config
      layout = config.options[:indentation]
      rules.concat(layout.values_at(:newline, :indent, :dedent)) if layout
      (config.declared_tokens + rules).uniq.freeze
    end

    attr_reader :token_types

    def size = @rows.length / 3

    def type(index) = @token_types.fetch(type_id(index))
    def type_id(index) = @rows.fetch(row_index(index))
    def byte_begin(index) = @rows.fetch(row_index(index) + 1)
    def byte_end(index) = @rows.fetch(row_index(index) + 2)

    def text(index)
      first = byte_begin(index)
      @sources.fetch(index, @source).byteslice(first, byte_end(index) - first)
    end

    def value(index)
      @values.fetch(index) { text(index) }
    end

    def channel(index)
      row_index(index)
      @channels.fetch(index, :default)
    end

    def location(index)
      @locations.fetch(index) do
        first = byte_begin(index)
        last = byte_end(index)
        position_index = @position_index[0] ||= PositionIndex.new(@source, @utf8)
        position_index.token_location(first, last, @filename, eager_columns: @eager_columns)
      end
    end

    def each
      return enum_for(__method__) { size } unless block_given?

      offset = 0
      while offset < @rows.length
        yield @rows[offset], @rows[offset + 1], @rows[offset + 2]
        offset += 3
      end
      self
    end

    def to_tokens
      Array.new(size) do |index|
        type = type(index)
        value = value(index)
        next [type, value] unless @token_kind == :struct

        location = location(index)
        if (trivia = @trivia[index]) || channel(index) != :default
          Runtime::ChannelToken.new(type: type, value: value, location: location,
                                    channel: channel(index), leading_trivia: trivia || Runtime::EMPTY_TRIVIA)
        else
          Runtime::Token.new(type: type, value: value, location: location)
        end
      end
    end

    def initialize(rows, types, source, filename, config, values: {}, sources: {}, locations: {}, channels: {}, trivia: {})
      @rows = rows.freeze
      @token_types = types.freeze
      @source = source.frozen? ? source : source.dup.freeze
      @filename = filename.is_a?(String) ? filename.dup.freeze : filename
      @token_kind = config.token_kind
      @eager_columns = config.options[:eager_columns] == true
      @utf8 = config.encoding == Encoding::UTF_8
      @values = values.freeze
      @sources = sources.freeze
      @locations = locations.freeze
      @channels = channels.freeze
      @trivia = trivia.freeze
      @position_index = []
      freeze
    end
    private_class_method :new

    private

    def row_index(index)
      raise IndexError, "token index #{index} is outside the tape" unless index.is_a?(Integer) && index >= 0 && index < size

      index * 3
    end

    class PositionIndex
      def initialize(source, utf8)
        @newlines = []
        @continuations = []
        source = source.b
        position = -1
        while (position = source.byteindex(LF, position + 1))
          @newlines << position
        end
        return unless utf8 && !source.ascii_only?

        source.each_byte.with_index { |byte, index| @continuations << index if (byte & 0xc0) == 0x80 }
      end

      def token_location(first, last, filename, eager_columns:)
        line_begin, column_begin = location(first)
        line_end, column_end = location(last)
        Runtime::Location.new(filename: filename, byte_begin: first, byte_end: last, line_begin: line_begin,
                              line_end: line_end, column_values: [column_begin, column_end], eager_columns: eager_columns)
      end

      private

      def location(position)
        line = before(@newlines, position)
        start = line.zero? ? 0 : @newlines[line - 1] + 1
        continuations = before(@continuations, position) - before(@continuations, start)
        [line + 1, position - start - continuations + 1]
      end

      def before(offsets, position)
        offsets.bsearch_index { |offset| offset >= position } || offsets.length
      end
    end

    module FastScan
      def self.eligible?(klass, source)
        spec = klass.__flexr_spec
        return false unless source.instance_of?(String) && source.singleton_methods.empty? &&
          defined?(Runtime::Boundary) && Runtime::Boundary.standard_lexer?(klass)

        return false unless spec.eof_rules.empty? && !spec.options[:indentation] && !spec.options[:keyword_tables] && !spec.options[:reject]
        return false unless spec.rules.all? do |rule|
          !rule.channel && (rule.emit? || rule.skip?) &&
            (!rule.respond_to?(:after_token) || (!rule.after_token && !rule.not_after_token))
        end

        spec.encoding != Encoding::UTF_8 || source.ascii_only? || source.b.force_encoding(Encoding::UTF_8).valid_encoding?
      end

      def tape_rows(types)
        prepare_tape_rows
        ids = types.each_with_index.to_h
        rows = []
        while (type = next_token)
          append_tape_row(rows, ids.fetch(type))
        end
        rows
      end

      def prepare_tape_rows
        source = @tape_bytes = input.b
        @tape_utf8_columns = utf8_input? && !input.ascii_only?
        @tape_next_lf = source.byteindex(LF, @position)
        self
      end

      def append_tape_row(rows, type_id)
        rows.push(type_id, @text_start, @match_end)
      end

      private

      def execute(rule)
        @pending = rule.action[1] if rule.emit?
      end

      def advance_location!(starting, ending)
        source = @tape_bytes
        while @tape_next_lf && @tape_next_lf < ending
          @line += 1
          @column = 1
          starting = @tape_next_lf + 1
          @tape_next_lf = source.byteindex(LF, starting)
        end
        @column += ending - starting
        return unless @tape_utf8_columns

        while starting < ending
          @column -= 1 if (source.getbyte(starting) & 0xc0) == 0x80
          starting += 1
        end
      end
    end

    module Capture
      def __flexr_prepare_tape_capture
        @tape_emissions = {}.compare_by_identity
      end

      def __flexr_tape_emission(token)
        key = token.is_a?(Runtime::Token) ? token.location : token
        @tape_emissions.fetch(key) { raise ArgumentError, "token tape requires tokens emitted with a source range" }
      end

      def __flexr_prepare_delegated_child(child)
        child.extend(Capture).__flexr_prepare_tape_capture
      end

      def __flexr_capture_delegated_token(child, original, token, origin)
        if token.is_a?(Runtime::Token)
          @tape_emissions[token.location] = [@buffer, token.location]
        else
          _, location = child.__flexr_tape_emission(original)
          @tape_emissions[token] = [@buffer, rebase_delegated_location(location, origin)]
        end
      end

      def __flexr_capture_tape(types, channels)
        __flexr_prepare_tape_capture
        tokens = self.tokens(channels: channels)
        ids = types.each_with_index.to_h
        rows = []
        values, sources, locations, token_channels, trivia = Array.new(5) { {} }
        root_source = @buffer.source
        snapshots = {}.compare_by_identity
        tokens.each_with_index do |token, index|
          buffer, location, channel = __flexr_tape_emission(token)
          type = token[0]
          value = token[1]
          id = ids.fetch(type) { ids[type] = ids.size }
          rows.push(id, location.byte_begin, location.byte_end)
          source = buffer.source
          unless source.equal?(root_source)
            sources[index] = snapshots.fetch(source) { snapshots[source] = source.frozen? ? source : source.dup.freeze }
          end
          values[index] = value
          locations[index] = location
          channel = token.channel if token.is_a?(Runtime::Token)
          token_channels[index] = channel if channel && channel != :default
          trivia[index] = token.leading_trivia if token.is_a?(Runtime::Token) && !token.leading_trivia.empty?
        end

        metadata = { values: values, sources: sources, locations: locations, channels: token_channels, trivia: trivia }
        [rows, ids.keys, metadata]
      end

      def emit(type, value = text)
        token = super
        if token.is_a?(Runtime::Token)
          @tape_emissions[token.location] = [@buffer, token.location]
        else
          @tape_emissions[token] = [@buffer, last_location]
        end
        token
      end

      private

      def execute(rule)
        result = super
        if rule.channel && @pending && !@pending.equal?(@__flexr_recovery_token) &&
            (entry = @tape_emissions[@pending])
          entry[2] = rule.channel
        end
        result
      end

      def adjust_indentation(location)
        super(location || last_location)
      end

      def indentation_token(kind, location)
        token = super
        point = if token.is_a?(Runtime::Token)
          token.location
        else
          position = location ? location.byte_begin : @position
          line = location ? location.line_begin : @line
          column = location ? location.column_begin : @column
          Runtime::Location.new(filename: @filename, byte_begin: position, byte_end: position,
                                line_begin: line, line_end: line, column_begin: column, column_end: column)
        end
        @tape_emissions[token.is_a?(Runtime::Token) ? point : token] = [@buffer, point]
        token
      end

      def delegated_tokens(lexer_class, source, origin)
        super(lexer_class, source, origin, capture_tape: self)
      end
    end

    module WorkerCursor
      def tape_lexer
        @lexer.extend(FastScan).prepare_tape_rows
      end
    end

    class WorkerTokens
      attr_reader :type_ids

      def initialize(lexer_class, source, filename)
        config = lexer_class.__flexr_config
        @source = source
        @filename = filename
        @types = lexer_class.token_types
        @type_ids = @types.each_with_index.to_h.freeze
        @structured = config.token_kind == :struct
        @utf8 = config.encoding == Encoding::UTF_8
        @eager_columns = config.options[:eager_columns] == true
      end

      def append_to(tokens, rows, offset)
        positions = (@positions ||= PositionIndex.new(@source, @utf8)) if @structured
        while offset < rows.length
          type = @types.fetch(rows[offset])
          first = rows[offset + 1]
          last = rows[offset + 2]
          value = @source.byteslice(first, last - first)
          tokens << if positions
            location = positions.token_location(first, last, @filename, eager_columns: @eager_columns)
            Runtime::Token.new(type: type, value: value, location: location)
          else
            [type, value]
          end
          offset += 3
        end
      end
    end

    private_constant :Capture, :LF
  end
end
