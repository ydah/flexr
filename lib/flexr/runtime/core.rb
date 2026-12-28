# frozen_string_literal: true

module Flexr
  module Runtime
    Match = Struct.new(:rule, :start_pos, :end_pos, :total_end_pos, :capture, keyword_init: true)
    EMPTY_CAPTURES = {}.freeze

    def initialize(input, filename: nil, error_mode: :raise, max_token_size: 16 * 1024 * 1024,
                   max_lookahead_size: nil, max_buffer_size: 64 * 1024 * 1024,
                   max_state_stack: 1024, max_steps: nil, cancellation: nil, retain_input: true,
                   freeze_input: true, chunk_size: Runtime::Buffer::DEFAULT_CHUNK_SIZE)
      raise ArgumentError, "unsupported error_mode: #{error_mode.inspect}" unless %i[raise token panic].include?(error_mode)
      raise ArgumentError, "max_token_size must be non-negative" if max_token_size.to_i.negative?
      raise ArgumentError, "max_lookahead_size must be non-negative" if max_lookahead_size&.to_i&.negative?
      raise ArgumentError, "max_buffer_size must be non-negative" if max_buffer_size.to_i.negative?
      raise ArgumentError, "max_state_stack must be non-negative" if max_state_stack.to_i.negative?
      raise ArgumentError, "max_steps must be non-negative" if max_steps&.to_i&.negative?
      raise ArgumentError, "cancellation must respond to call" if cancellation && !cancellation.respond_to?(:call)

      self.class.__flexr_compile_runtime!
      config = self.class.__flexr_config
      @buffer = Runtime::Buffer.new(
        input, chunk_size: chunk_size, max_buffer_size: max_buffer_size,
        retain_input: retain_input, freeze_input: freeze_input, filename: filename, encoding: config.encoding
      )
      @retain_input = retain_input
      @freeze_input = freeze_input
      @filename = filename
      @error_mode = error_mode
      @token_kind = config.token_kind
      @accel_mode = config.options.fetch(:accel, :auto)
      @max_token_size = max_token_size.to_i
      @max_lookahead_size = (max_lookahead_size || max_token_size).to_i
      @max_state_stack = max_state_stack.to_i
      @max_steps = max_steps&.to_i
      @cancellation = cancellation.respond_to?(:arity) ? cancellation : cancellation&.method(:call)
      @steps = 0
      reset_input_cursor(input, config.encoding)
      @on_error = nil
      @interpreter = nil
      @generated_scanner = generated_runtime? && respond_to?(:scan_one, true) && !@buffer.push_source
      @generated_execute = generated_runtime? && respond_to?(:__flexr_generated_execute, true)
      @generated_loop = respond_to?(:__flexr_generated_next_token, true)
    end

    attr_reader :filename, :error_mode, :buffer, :max_token_size, :max_lookahead_size, :steps

    attr_writer :on_error

    def __flexr_recovers_unmatched?
      @on_error || @error_mode != :raise
    end

    def input
      @buffer.source
    end

    # Leaves through break: with a method-level rescue, Ruby 4.1 throws an object for every return.
    def next_token(expect: nil)
      token = expect.nil? && @generated_loop && __flexr_generated_next_token
      if false.equal?(token)
        unless expect.nil?
          # Parsers pass the same frozen Array for a state, so its set is built once.
          expected = @__flexr_expected if expect.frozen? && expect.equal?(@__flexr_expect)
          unless expected
            expected = @__flexr_expected = Configuration.expected_tokens!(expect).to_h { |type| [type, true] }
            @__flexr_expect = expect
          end
        end

        until @halted
          activate_pending_inputs if @__flexr_pending_inputs
          adopt_loaded_input if !@stable_input_end && @retain_input
          consume_step! if scan_steps_guarded?

          if eof? && @pending.nil?
            eof_action = self.class.__flexr_spec.eof_rules[@state]
            if eof_action && !@eof_fired_states[@state]
              @eof_fired_states[@state] = true
              @match_start = @position
              @match_end = @position
              @text_start = @position
              @text_line = @line
              @text_column = @column
              @matched = nil
              instance_exec(&eof_action)
              token = @pending
              @pending = nil
              break token if token
              next
            end
            if @__flexr_input_frames
              break if defer_input_resume?

              resume_suspended_input
              next
            end
            break
          end

          match = if @generated_scanner && !expected
            scan_one
          else
            (@interpreter ||= Runtime::Interpreter.new(self)).scan(expected)
          end
          unless match
            unless eof?
              token = handle_unmatched_byte(expected)
              next unless token

              break token
            end
            break
          end
          @match_start = match.start_pos
          @match_end = match.end_pos
          scan_state = @state
          if @more_start
            @text_start = @more_start
            @text_line = @more_line
            @text_column = @more_column
          else
            @text_start = @match_start
            @text_line = @line
            @text_column = @column
          end
          @matched = nil
          @more_requested = false
          @position = match.end_pos
          empty_match = match.end_pos == match.start_pos
          @active_rule = match.rule
          begin
            if match.capture
              execute_with_captures(match)
            else
              execute(match.rule)
            end
            finalize_more
            ensure_progress!(match, scan_state, empty_match: empty_match) unless
              @position > match.start_pos && @non_progress_signatures.empty?
            ensure_token_size! if @token_limit_required
            update_position
            discard_consumed_input! unless @retain_input
          ensure
            @active_rule = nil
          end
          token = @pending
          @pending = nil
          break token if token
        end
      else
        token
      end
    rescue StopIteration => e
      e.result
    end

    def each_token
      return enum_for(__method__) unless block_given?

      loop do
        token = next_token
        break unless token

        if @token_kind == :yield
          yield(*token)
        else
          yield token
        end
      end
      self
    end

    def tokens(channels: :default)
      raise ArgumentError, "channels must be :default or :all" unless %i[default all].include?(channels)

      result = []
      while (token = next_token)
        result << token
      end
      result
    end

    def racc_next_token(expect: nil)
      token = expect.nil? ? next_token : next_token(expect: expect)
      token ? [token[0], token[1]] : [false, "$end"]
    end

    def text
      return @matched if @matched

      @matched = @buffer.byteslice(@text_start, @match_end - @text_start)
    end

    def captures = EMPTY_CAPTURES

    def text_bytesize
      @match_end - @text_start
    end

    def byte_pos
      @position
    end

    def more_text_start
      @more_start
    end

    def defer_token_size_check!(size, rule: nil)
      return if size <= @max_token_size

      raise Runtime::TokenTooLargeError.new(
        filename: @filename, byte_pos: @more_start || @position, line: @line,
        rule: diagnostic_rule(rule || @active_rule)
      )
    end

    def ensure_lookahead_size!(size, rule: nil)
      return if size <= @max_lookahead_size

      raise Runtime::LookaheadTooLargeError.new(
        filename: @filename, byte_pos: @position, line: @line,
        rule: diagnostic_rule(rule || @active_rule)
      )
    end

    def consume_step!(count = 1)
      return unless scan_steps_guarded?

      @steps += count
      if @max_steps && @steps > @max_steps
        raise Runtime::StepLimitError.new(
          filename: @filename, byte_pos: @position, line: @line, rule: @active_rule
        )
      end
      return unless cancelled?

      raise Runtime::CancelledError.new(
        filename: @filename, byte_pos: @position, line: @line, rule: @active_rule
      )
    end

    def scan_steps_guarded?
      !@max_steps.nil? || !@cancellation.nil?
    end

    def token_limit_required?
      @token_limit_required
    end

    def utf8_input?
      self.class.__flexr_config.encoding == Encoding::UTF_8
    end

    def valid_utf8_at?(position)
      @valid_utf8_input || !utf8_input? || @buffer.valid_utf8_at?(position)
    end

    def utf8_boundary?(position)
      !utf8_input? || @buffer.utf8_boundary?(position)
    end

    def lineno
      @line
    end

    alias line lineno

    def state
      @state
    end

    def beginning_of_line?
      @bol
    end

    def __flexr_beginning_of_line_at?(position, scan_start)
      position == scan_start ? beginning_of_line? : @buffer.getbyte(position - 1) == 0x0a
    end

    def __flexr_dfa_start(dfa, position, scan_start = @position)
      return dfa.start unless dfa.starts

      dfa.start_at(@buffer, position, __flexr_beginning_of_line_at?(position, scan_start))
    end

    def binary_input
      source = @buffer.source
      source.encoding == ::Encoding::BINARY ? source : source.b
    end

    def emit(type, value = text)
      @pending = case @token_kind
      when :struct
        Runtime::Token.__flexr_build(type: type, value: value, location: last_location)
      else
        [type, value]
      end
    end

    def skip
      @pending = nil
    end

    def error!(message)
      details = @__flexr_error_details
      @__flexr_error_details = nil
      deferred = details if details.is_a?(Proc)
      continuation, diagnostic = details unless deferred
      error = LexError.new(message, filename: @filename, byte_pos: @match_start, line: @text_line, text: text,
                           continuation: continuation, diagnostic: diagnostic, &deferred)
      if @on_error
        action = @on_error.call(error)
        return @pending = nil if action == :skip
        raise error if action == :raise
        if action == :halt
          @halted = true
          return @pending = nil
        end
        return emit(:error, text) if action == :token

        raise Runtime::InvalidRecoveryActionError.new(
          action: action, filename: @filename, byte_pos: @match_start, line: @text_line,
          text: text, rule: @active_rule
        )
      end
      case @error_mode
      when :token
        emit(:error, text)
      when :panic
        @pending = nil
      else
        raise error
      end
    end

    def echo
      emit(nil, text)
    end

    def reject
      diagnostic = Diagnostics.error(
        "FLEXR-E013", "reject is not supported by flexr",
        location: [@position, @position],
        help: "use a state transition and less(n) to express the fallback"
      )
      raise CompileError.new(diagnostic.message, diagnostic: diagnostic, filename: @filename, byte_pos: @position)
    end

    def push(name)
      ensure_state!(name)
      if @state_stack.length >= @max_state_stack
        raise Runtime::StateStackOverflowError.new(
          "state stack exceeds max_state_stack (#{@max_state_stack})",
          filename: @filename, byte_pos: @position, line: @line, text: text,
          rule: @active_rule
        )
      end

      @state_stack << @state
      @state = name.to_sym
    end

    alias push_state push

    def pop
      @state = @state_stack.pop || :initial
    end

    alias pop_state pop

    def begin_state(name)
      ensure_state!(name)
      @state = name.to_sym
    end

    alias state= begin_state

    def less(count)
      matched_bytes = @match_end - @match_start
      raise ArgumentError, "less must not exceed matched bytes" if count.negative? || count > matched_bytes

      new_position = @match_start + count
      raise ArgumentError, "less must end at a UTF-8 codepoint boundary" if
        utf8_input? && !@buffer.utf8_boundary?(new_position)

      @position = new_position
      @match_end = @position
      @matched = nil
    end

    def more
      @more_requested = true
    end

    def last_location
      line_begin = @text_line || @line
      column_begin = @text_column || @column
      if @simple_location_input
        line_end = line_begin
        column_end = column_begin + @match_end - @text_start
      else
        line_end, column_end = location_after(@text_start, @match_end, line: line_begin, column: column_begin)
      end
      filename = @filename
      filename = -filename if filename.is_a?(String) && !filename.frozen?
      Runtime::Location.__flexr_build(
        filename: filename, byte_begin: @text_start, byte_end: @match_end, line_begin: line_begin,
        column_begin: column_begin, line_end: line_end, column_end: column_end
      )
    end

    private

    def reset_input_cursor(input, encoding)
      @string_input = input.is_a?(String)
      input = @buffer.source if @string_input
      measure_input(@string_input && input.frozen? ? input : nil, encoding)
      @position = @match_start = @match_end = @text_start = 0
      @line = @column = @text_line = @text_column = 1
      @state = :initial
      @state_stack = []
      @pending = @matched = @active_rule = @__flexr_leading_trivia = nil
      @bol = true
      @more_start = @more_line = @more_column = nil
      @more_requested = @halted = false
      @non_progress_signatures = {}
      @eof_fired_states = {}
    end

    # Fills the facts that let scans read a frozen input directly.
    def measure_input(input, encoding)
      @stable_input_end = input&.bytesize
      @__flexr_stable_scan_source = @stable_input_end && @retain_input && input
      @valid_utf8_input = @stable_input_end && (encoding != Encoding::UTF_8 || input.ascii_only? || begin
        bytes = input.encoding == Encoding::UTF_8 ? input : input.dup.force_encoding(Encoding::UTF_8)
        bytes.valid_encoding?
      end)
      @__flexr_ascii_source = @stable_input_end && @retain_input && input.ascii_only? && input
      @simple_location_input = @__flexr_ascii_source && !input.include?("\n")
      @__flexr_newline_at = nil
      @token_limit_required = !@stable_input_end || @stable_input_end > @max_token_size
    end

    # An IO that has been read to its end scans like String input.
    def adopt_loaded_input
      return if @string_input || !(source = @buffer.load_source)

      measure_input(source, self.class.__flexr_config.encoding)
      @__flexr_generated_scan_state = nil
      clear_input_scanners
    end

    def clear_input_scanners
      @interpreter = @__flexr_whole_scanner = @__flexr_whole_utf8_scanner = @__flexr_generated_accel_scanner = nil
    end

    def execute(rule)
      return __flexr_generated_execute(rule) if @generated_execute

      case rule.action
      when :skip
        nil
      when Array
        emit(rule.action[1], text)
      else
        __flexr_action(rule)
      end
    end

    def __flexr_action(rule)
      instance_exec(&rule.action)
    end

    def finalize_more
      if @more_requested
        @more_start = @text_start
        @more_line = @text_line
        @more_column = @text_column
      else
        @more_start = nil
        @more_line = nil
        @more_column = nil
      end
      @more_requested = false
    end

    def generated_runtime?
      self.class.respond_to?(:__flexr_generated?) && self.class.__flexr_generated?
    end

    def ensure_token_size!
      return unless @token_limit_required

      actual_size = @match_end - @text_start
      defer_token_size_check!(actual_size, rule: @active_rule)
    end

    def force_empty_match_progress!
      return if eof?

      length = utf8_input? ? @buffer.utf8_character_length(@position) : 1
      ending = @position + length
      advance_location!(@position, ending)
      @position = ending
      @bol = @buffer.getbyte(@position - 1) == 0x0a
    end

    def update_position
      return if @match_end == @match_start

      if @simple_location_input
        @column += @match_end - @match_start
        @bol = @match_end.zero?
        return
      end

      advance_location!(@match_start, @match_end)
      @bol = @match_end.zero? || @buffer.getbyte(@match_end - 1) == 0x0a
    end

    def handle_unmatched_byte(expected = nil)
      bad = @buffer.byteslice(@position, 1)
      character = unmatched_character_label if (@on_error || @error_mode == :raise) && utf8_input? && !bad.ascii_only?
      details = unmatched_input_details(expected)
      @match_start = @position
      @match_end = @position + 1
      @text_start = @match_start
      @text_line = @line
      @text_column = @column
      @matched = nil
      @position += 1
      @non_progress_signatures.clear
      advance_location!(@match_start, @match_end)
      @bol = bad.to_s.b == "\n"
      previous_details = @__flexr_error_details
      @__flexr_error_details = details
      begin
        error!("unexpected byte #{bad.inspect}#{character}")
      ensure
        @__flexr_error_details = previous_details
      end
      token = @pending
      @pending = nil
      discard_consumed_input! unless @retain_input
      token
    end

    # Only looks at bytes that are already read, because reading an IO can wait.
    def unmatched_character_label
      character = @buffer.byteslice(@position, [4, @buffer.bytesize - @position].min).force_encoding(Encoding::UTF_8)[0]
      " of #{character.inspect} (U+#{character.ord.to_s(16).upcase.rjust(4, '0')})" if character.valid_encoding?
    end

    def unmatched_input_details(expected)
      return unless (@on_error || @error_mode == :raise) && self.class.__flexr_config.backend != :firstmatch

      search = ErrorContinuation.new(self, expected)
      buffer = @buffer
      start = @position
      state = self.state
      build = lambda do
        continuation = search.find
        [continuation, continuation && unmatched_input_diagnostic(continuation, buffer, start, state)]
      end
      source = @__flexr_stable_scan_source
      source.instance_of?(String) && source.singleton_methods.empty? ? build : build.call
    end

    def unmatched_input_diagnostic(continuation, buffer, start, state)
      byte_pos = continuation.byte_pos
      first = last = byte_pos
      if continuation.eof
        message = "unexpected end of input"
      else
        last += 1
        if utf8_input?
          # Editor diagnostic ranges cannot split a UTF-8 character.
          start_limit = [buffer.base_offset, byte_pos - 3].max
          first -= 1 while first > start_limit && (buffer.getbyte(first) & 0xc0) == 0x80
          end_limit = [buffer.bytesize, first + 4].min
          last += 1 while last < end_limit && (buffer.getbyte(last) & 0xc0) == 0x80
        end
        unexpected = buffer.byteslice(first...last)
        if utf8_input?
          unexpected.force_encoding(Encoding::UTF_8)
          last = first unless unexpected.valid_encoding?
        end
        message = "unexpected input #{unexpected.inspect}"
      end
      suffix = continuation.suffix
      help = if unexpected && first <= start
        "no token can start with #{unexpected.inspect} here in state :#{state}"
      elsif suffix == ""
        "remove input after the matched prefix"
      elsif suffix
        continuation.eof ? "append #{suffix.inspect}" : "complete the matched prefix with #{suffix.inspect}"
      end
      Diagnostics.error("FLEXR-E000", message, location: [first, last], help: help)
    end

    def eof?
      return @position >= @stable_input_end if @stable_input_end
      return @position >= @buffer.bytesize if @string_input

      @buffer.eof?(@position)
    end

    def ensure_state!(name)
      return if self.class.__flexr_config.states.key?(name.to_sym)

      diagnostic = Diagnostics.error("FLEXR-E003", "undefined state: #{name}", location: [@position, @position])
      raise CompileError.new(diagnostic.message, diagnostic: diagnostic, filename: @filename, byte_pos: @position)
    end

    def ensure_progress!(match, scan_state, empty_match:)
      if @position > match.start_pos
        @non_progress_signatures.clear
        return
      end
      return if @halted

      if empty_match && @state == scan_state && self.class.__flexr_config.options[:allow_empty_match]
        force_empty_match_progress!
        @non_progress_signatures.clear
        return
      end

      signature = [match.start_pos, scan_state, match.rule.index]
      repeated = @non_progress_signatures.key?(signature)
      @non_progress_signatures[signature] = true
      return if @state != scan_state && !repeated

      raise Runtime::NonProgressError.new(
        filename: @filename, byte_pos: match.start_pos, line: @line,
        text: text, rule: match.rule
      )
    end

    def advance_location!(starting, ending)
      return if ending <= starting

      if @simple_location_input
        @column += ending - starting
        return
      end

      if (source = @__flexr_ascii_source)
        # No newline lies in [@__flexr_newline_from, @__flexr_newline_at).
        newline = @__flexr_newline_at
        unless newline && @__flexr_newline_from <= starting && starting <= newline
          newline = source.byteindex("\n", starting) || @stable_input_end
          @__flexr_newline_from = starting
        end
        if newline >= ending
          @column += ending - starting
        else
          while newline < ending
            @line += 1
            last = newline
            newline = source.byteindex("\n", newline + 1) || @stable_input_end
          end
          @__flexr_newline_from = last + 1
          @column = ending - last
        end
        @__flexr_newline_at = newline
        return
      end

      value = location_value(starting, ending)
      location_bytes = value.b
      newline_count = location_bytes.count("\n")
      if newline_count.zero?
        @column += display_length(value)
      else
        tail = value.byteslice(((location_bytes.rindex("\n") || -1) + 1)..).to_s
        @line += newline_count
        @column = display_length(tail) + 1
      end
    end

    def location_after(starting, ending, line:, column:)
      return [line, column] if ending <= starting

      newline = @__flexr_newline_at
      return [line, column + ending - starting] if @simple_location_input ||
        (newline && @__flexr_ascii_source && @__flexr_newline_from <= starting && ending <= newline)

      value = location_value(starting, ending)
      location_bytes = value.b
      newline_count = location_bytes.count("\n")
      return [line, column + display_length(value)] if newline_count.zero?

      tail = value.byteslice(((location_bytes.rindex("\n") || -1) + 1)..).to_s
      [line + newline_count, display_length(tail) + 1]
    end

    def display_length(value)
      return value.bytesize unless utf8_input?
      return value.bytesize if value.ascii_only?

      utf8 = value.encoding == Encoding::UTF_8 ? value : value.dup.force_encoding(Encoding::UTF_8)
      # An unmatched character is consumed byte by byte, and only its first byte starts a column.
      utf8.valid_encoding? ? utf8.length : value.b.count("^\x80-\xBF".b)
    end

    def location_value(starting, ending)
      return @matched if @matched && starting == @text_start && ending == @match_end

      @buffer.byteslice(starting, ending - starting).to_s
    end

    def discard_consumed_input!
      @buffer.discard_before(@more_start || @position)
    end

    def cancelled?
      return false unless @cancellation

      @cancellation.arity.zero? ? @cancellation.call : @cancellation.call(self)
    end

    def diagnostic_rule(rule)
      return rule unless rule.is_a?(Integer) && rule >= 0

      self.class.__flexr_rules.fetch(rule, rule)
    end

    if defined?(BATCH_HOOK_NAMES)
      BATCH_HOOK_SOURCES = BATCH_HOOK_NAMES.to_h do |name|
        [name, instance_method(name).source_location.map(&:freeze).freeze]
      end.freeze
      private_constant :BATCH_HOOK_SOURCES
    end
  end
end
