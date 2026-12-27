# frozen_string_literal: true

module Flexr
  module Runtime
    module TokenBatch
      STRING_METHODS = %i[byteslice getbyte to_f to_i].freeze
      # Shorter inputs do not repay the checks for replaced methods.
      RUNTIME_BATCH_BYTES = 256
      private_constant :STRING_METHODS, :RUNTIME_BATCH_BYTES

      def tokens(channels: :default)
        return super unless channels == :default

        if defined?(__flexr_generated_token_batch)
          batch = __flexr_generated_token_batch
          return batch if batch
        elsif (batch = __flexr_runtime_token_batch)
          while (token = next_token)
            batch << token
          end
          return batch
        end
        super
      end

      def __flexr_runtime_token_batch
        source = @__flexr_stable_scan_source
        return unless source && @position.zero? && @stable_input_end >= RUNTIME_BATCH_BYTES && @valid_utf8_input &&
          @state == :initial && !@generated_scanner && !scan_steps_guarded? && !@token_limit_required &&
          !@halted && !@pending && !@more_start && !@more_requested && !@__flexr_pending_inputs && !@__flexr_input_frames &&
          source.instance_of?(String) && source.singleton_methods.empty? && TokenBatch.default_hooks?(self)

        @interpreter ||= Interpreter.new(self)
        return unless @interpreter.respond_to?(:token_batch)

        result, position, last_start, text = @interpreter.token_batch(@filename)
        return if !position || position.zero?

        @position = @match_end = position
        @match_start = @text_start = last_start
        @text_line, @text_column = location_after(0, last_start, line: 1, column: 1)
        @line, @column = location_after(last_start, position, line: @text_line, column: @text_column)
        @bol = source.getbyte(position - 1) == 0x0a
        @matched = text
        result
      end
      private :__flexr_runtime_token_batch

      def self.default_hooks?(lexer)
        return false unless defined?(BATCH_HOOK_SOURCES)

        # Calling singleton_class would give every lexer its own class and defeat YJIT's inline caches.
        # Private singleton methods that matter fail the owner checks below.
        return false unless lexer.singleton_methods.empty? && Boundary.standard_lexer?(lexer.class)
        buffer = lexer.buffer
        return false unless buffer.instance_of?(Buffer) && buffer.method(:byteslice).source_location == BUFFER_BYTESLICE
        return false unless Array.instance_method(:<<).source_location.nil?
        integer_conversion = Integer.instance_method(:to_f)
        return false unless integer_conversion.owner.equal?(Integer) && integer_conversion.source_location.nil?
        return false unless STRING_METHODS.all? do |name|
          method = String.instance_method(name)
          method.owner.equal?(String) && method.source_location.nil?
        end

        # Batches keep to the default channel, leave out actions that could reject, and generated ones report their end to
        # the left context themselves.
        passing = []
        passing << Lookbehind if defined?(Lookbehind)
        passing << Channels if defined?(Channels)
        passing << Reject if defined?(Reject)
        passing << Keywords::Emission if defined?(Keywords::Emission) && !lexer.class.__flexr_config.options[:keyword_tables]
        # Only generated batches choose rules by the previous token.
        passing << TokenFilters if lexer.class.__flexr_token_filters && lexer.class.private_method_defined?(:__flexr_generated_token_batch)
        BATCH_HOOK_SOURCES.all? do |name, source|
          method = lexer.method(name)
          method = method.super_method while passing.include?(method.owner)
          method.owner.equal?(Runtime) && method.source_location == source
        end
      end
    end

    prepend TokenBatch
  end
end
