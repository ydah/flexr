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

        # Tokens from the start of the input up to the first match that needs
        # next_token, and the progress of ScanKernel.collection_source.
        def token_batch(filename)
          types = token_types
          return unless @fixed_machine && types.any?

          struct = @config.token_kind == :struct
          unless respond_to?(:collect_tokens)
            source = ScanKernel.collection_source(SpecializedScanners.layout(@fixed_machine.dfa), struct: struct)
            self.class.class_eval(source, __FILE__, __LINE__)
          end
          source = @scan_source
          result = []
          progress = [0, nil, nil]
          if struct
            breaks = @config.encoding == Encoding::UTF_8 && !source.ascii_only? ? NOT_PLAIN : "\n"
            progress.push(1, 1, 0, filename.is_a?(String) ? -filename : filename, breaks)
          end
          nil while collect_tokens(source, types, result, progress)
          [result, *progress]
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

    Interpreter.singleton_class.prepend(SpecializedScanners::Construction)
    DSL.prepend(SpecializedScanners::Compilation)
  end
end
