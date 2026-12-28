# frozen_string_literal: true

module Flexr
  module Runtime
    # Token batches of lexers that were not generated. It is apart from the interpreter, which loads with the first token.
    module InterpretedBatch
      # Shorter inputs do not repay the checks for replaced methods.
      BATCH_BYTES = 256
      private_constant :BATCH_BYTES

      def tokens(channels: :default)
        batch = __flexr_runtime_token_batch if channels == :default && !defined?(__flexr_generated_token_batch)
        batch || super
      end

      def __flexr_runtime_token_batch
        source = @__flexr_stable_scan_source
        return unless source && @position.zero? && @stable_input_end >= BATCH_BYTES && @valid_utf8_input &&
          @state == :initial && !@generated_scanner && !scan_steps_guarded? && !@token_limit_required &&
          !@halted && !@pending && !@more_start && !@more_requested && !@__flexr_pending_inputs && !@__flexr_input_frames &&
          source.instance_of?(String) && source.singleton_methods.empty? && TokenBatch.default_hooks?(self)

        interpreter = (@interpreter ||= Interpreter.new(self))
        progress = interpreter.batch_progress(@filename) if interpreter.respond_to?(:batch_progress)
        return unless progress

        result = []
        # As in generated batches, stop when the tokens between those from next_token do not repay the way back.
        credit = 32
        while credit.positive?
          collected = result.size
          interpreter.batch_tokens(result, progress, @position, @line, @column)
          position, last_start, text = progress
          if last_start
            @match_start = @text_start = last_start
            @match_end = position
            @matched = nil
            @text_line, @text_column = location_after(@position, last_start, line: @line, column: @column)
            @line, @column = location_after(last_start, position, line: @text_line, column: @text_column)
            @position = position
            @bol = source.getbyte(position - 1) == 0x0a
            @matched = text
            @__flexr_leading_trivia = progress[8] if progress.size > 8
            @buffer.commit_left_context(position) if @buffer.respond_to?(:commit_left_context)
          end
          credit += result.size - collected - 4
          if interpreter.unmatched?
            begin
              token = handle_unmatched_byte
            rescue StopIteration => e # As in next_token, an on_error handler can end the input this way.
              unless (token = e.result)
                @__flexr_leading_trivia = nil
                return result
              end
            end
            token = __flexr_take_trivia(token) if token && @__flexr_leading_trivia
            result << token if token
          else
            token = next_token
            return result unless token

            result << token
          end
          break unless @interpreter.equal?(interpreter) && @__flexr_stable_scan_source.equal?(source) && !@halted && !@pending &&
            !@more_start && !@__flexr_pending_inputs && !@__flexr_input_frames && @non_progress_signatures.empty? &&
            singleton_methods.empty?
        end
        while (token = next_token)
          result << token
        end
        result
      end
      private :__flexr_runtime_token_batch
    end

    prepend InterpretedBatch
  end
end
