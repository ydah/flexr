# frozen_string_literal: true

module Flexr
  module Runtime
    # Runtime lexers generate their scanner methods in process. The first
    # interpreter of a compiled runtime lexer class builds an Interpreter
    # subclass whose scanners ScanKernel emits for the table layouts of that
    # class's machines only. Each lexer class has its own scanner methods,
    # and compile! swaps lazy tables for eager ones, so the class is built
    # again for each compiled specification. Generated lexers, Interpreter
    # subclasses, prepended scanner hooks, and lexers outside the main Ractor
    # use the general methods.
    module SpecializedScanners
      SCANNER_METHODS = %i[scan_fixed_source scan_with_conditions consider_acceptances trailing_length].freeze
      private_constant :SCANNER_METHODS

      module_function

      def layouts(compiled)
        ScanKernel::INTERPRETER_LAYOUTS.keys & compiled.machines.each_value.map { |machine| layout(machine.dfa) }
      end

      def layout(dfa)
        return :direct if dfa.direct

        dfa.respond_to?(:backup_memo_states) ? :lazy : :rows
      end

      def interpreter(lexer_class, compiled)
        layouts = layouts(compiled)
        interpreter = Class.new(Interpreter)
        interpreter.set_temporary_name("Flexr::Runtime::Interpreter(#{lexer_class.name || 'anonymous lexer'}: #{layouts.join(', ')})")
        ScanKernel.define(interpreter, :interpreter, layouts: layouts)
        interpreter.const_set(:SHARED_TABLES, { regions: {}, trailing: {}, push_backup: {} })
        config = lexer_class.__flexr_config
        if config.backend != :firstmatch && !config.options[:shortest_states] && compiled.rules.none?(&:trailing) &&
            !lexer_class.__flexr_token_filters && compiled.machines.one?
          interpreter.include(SingleMachine)
        end
        interpreter.prepend(SharedTables)
      end

      module SingleMachine
        NOT_PLAIN = /[^\x00-\x09\x0b-\x7f]/
        private_constant :NOT_PLAIN

        def initialize(lexer)
          super
          machine = @compiled.machines.fetch(:initial)
          @fixed_machine = machine if @scan_source && !machine.whole_tokens && !lexer.scan_steps_guarded? &&
            !lexer.token_limit_required? && fast_path?(machine)
        end

        def scan(expected = nil)
          return super unless @fixed_machine && !expected

          position = @lexer.byte_pos
          scan_fixed_source(@fixed_machine, position, @scan_source) if @lexer.valid_utf8_at?(position)
        end

        # The progress of ScanKernel.collection_source, or nil if next_token
        # has to read every token.
        def batch_progress(filename)
          return unless @fixed_machine && token_types.any?

          struct = @config.token_kind == :struct
          unless respond_to?(:collect_tokens)
            source = ScanKernel.collection_source(SpecializedScanners.layout(@fixed_machine.dfa), struct: struct, binary: @config.encoding == Encoding::BINARY)
            self.class.class_eval(source, __FILE__, __LINE__)
          end
          progress = [0, nil, nil]
          if struct
            breaks = @config.encoding == Encoding::UTF_8 && !@scan_source.ascii_only? ? NOT_PLAIN : "\n"
            progress.push(1, 1, 0, filename.is_a?(String) ? -filename : filename, breaks)
          end
          progress
        end

        # Collects tokens up to the next match that needs next_token.
        def batch_tokens(result, progress, position, line, column)
          progress[0] = position
          progress[1] = progress[2] = nil
          progress[3, 2] = line, column if progress.size > 3
          types = token_types
          nil while collect_tokens(@scan_source, types, result, progress)
        end

        private

        # Types by rule index. A skipped rule has nil, and a rule that needs next_token has false.
        def token_types
          self.class::SHARED_TABLES[:types] ||= @rules.map do |rule|
            next false unless rule.emit? || rule.skip?
            next (false if @config.token_kind == :struct) if rule.channel

            rule.action[1] if rule.emit?
          end.freeze
        end
      end

      module Batches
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
            end
            credit += result.size - collected - 4
            token = next_token
            return result unless token

            result << token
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

      module SharedTables
        def acceleration_regions_for(machine)
          self.class::SHARED_TABLES[:regions][machine.dfa] ||= super
        end

        def trailing_dfa(pattern)
          self.class::SHARED_TABLES[:trailing][pattern] ||= super
        end

        def push_backup_bytes(dfa)
          bounds = self.class::SHARED_TABLES[:push_backup]
          bounds.fetch(dfa) { bounds[dfa] = super }
        end
      end

      module Construction
        def new(lexer, ...)
          return super unless equal?(Interpreter) && Ractor.main? && !lexer.class.frozen? && !lexer.class.__flexr_generated?
          return super unless instance_method(:scan).owner.equal?(ShortestMatch)
          return super unless SCANNER_METHODS.all? { |name| instance_method(name).owner.equal?(Interpreter) }

          lexer.class.__flexr_interpreter.new(lexer, ...)
        end
      end

      module Compilation
        def __flexr_reset!
          super
          @__flexr_interpreter = nil
        end

        def __flexr_interpreter
          compiled = __flexr_runtime_compiled
          cached = @__flexr_interpreter
          return cached.last if cached&.first.equal?(compiled)

          (@__flexr_interpreter = [compiled, SpecializedScanners.interpreter(self, compiled)]).last
        end
      end
    end

    prepend SpecializedScanners::Batches
    Interpreter.singleton_class.prepend(SpecializedScanners::Construction)
    DSL.prepend(SpecializedScanners::Compilation)
  end
end
