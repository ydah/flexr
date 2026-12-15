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
