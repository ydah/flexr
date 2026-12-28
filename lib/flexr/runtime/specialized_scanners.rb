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
        interpreter.const_set(:SHARED_TABLES, { regions: {}, trailing: {}, push_backup: {}, collectors: {}.compare_by_identity, starts: {}.compare_by_identity,
                                                filtered: {}.compare_by_identity })
        config = lexer_class.__flexr_config
        unless config.backend == :firstmatch && lexer_class.__flexr_token_filters
          interpreter.include(Collection)
          interpreter.include(SingleMachine) if config.backend != :firstmatch && compiled.machines.one? && compiled.rules.none?(&:trailing) &&
            !lexer_class.__flexr_token_filters && !config.options[:shortest_states]
        end
        interpreter.prepend(SharedTables)
      end

      module SingleMachine
        def initialize(lexer)
          super
          machine = @compiled.machines.fetch(:initial)
          @fixed_machine = machine if @scan_source && !lexer.scan_steps_guarded? && !lexer.token_limit_required? &&
            !machine.whole_tokens && fast_path?(machine)
        end

        def scan(expected = nil)
          return super unless @fixed_machine && !expected

          position = @lexer.byte_pos
          scan_fixed_source(@fixed_machine, position, @scan_source) if @lexer.valid_utf8_at?(position)
        end
      end

      module Collection
        NOT_PLAIN = /[^\x00-\x09\x0b-\x7f]/
        private_constant :NOT_PLAIN

        # The progress of ScanKernel.collection_source, or nil if next_token
        # has to read every token.
        def batch_progress(filename)
          return unless token_types.any? && unfiltered_machines.each_value.any? { |machine| collector(machine) }

          progress = [0, nil, nil]
          if @config.token_kind == :struct
            breaks = @config.encoding == Encoding::UTF_8 && !@scan_source.ascii_only? ? NOT_PLAIN : "\n"
            progress.push(1, 1, 0, filename.is_a?(String) ? -filename : filename, breaks)
            progress << nil if token_channels.any?
          end
          progress
        end

        # Collects tokens up to the next match that needs next_token.
        def batch_tokens(result, progress, position, line, column)
          progress[0] = position
          progress[1] = progress[2] = @unmatched = nil
          progress[3, 2] = line, column if progress.size > 3
          progress[8] = @lexer.instance_variable_get(:@__flexr_leading_trivia)&.dup if progress.size > 8
          machine = unfiltered_machines.fetch(@lexer.state)
          return unless (name = collector(machine))
          return if @scan_source.bytesize > @lexer.max_lookahead_size && (@config.backend == :firstmatch || !fast_path?(machine))

          types = token_types
          nil while __send__(name, machine, @scan_source, types, result, progress)
        end

        # Whether the last batch_tokens ended where no firstmatch rule matches. Trying the rules again can read all input.
        def unmatched? = @unmatched

        private

        def unfiltered_machines = @lexer.class.__flexr_runtime_compiled.machines

        # The method that collects tokens in the states of a machine, or false.
        def collector(machine)
          collectors = self.class::SHARED_TABLES[:collectors]
          collectors.fetch(machine) do
            filters = !@lexer.class.__flexr_token_filters.nil?
            shortest = @config.options[:shortest_states]&.include?(machine.state_name)
            conditions = !fast_path?(machine)
            next collectors[machine] = false if shortest && (conditions || filters)
            next collectors[machine] = define_collector(:collect_matched_tokens) { ScanKernel.match_collection } if matches_by_method?(machine)

            next collectors[machine] = false if (machine.whole_tokens && !filters) || (conditions && !collects_conditions?(machine))

            layout = SpecializedScanners.layout(machine.dfa)
            collectors[machine] = define_collector(:"collect_#{layout}_#{'conditional_' if conditions}#{'shortest_' if shortest}tokens") do
              ScanKernel.table_collection(layout, conditions: conditions, filters: filters, keywords: keywords?, shortest: shortest)
            end
          end
        end

        def define_collector(name)
          unless respond_to?(name)
            source = ScanKernel.collection_source(name: name, struct: @config.token_kind == :struct,
                                                  binary: @config.encoding == Encoding::BINARY, keywords: keywords?,
                                                  channels: @config.token_kind == :struct && token_channels.any?, **yield)
            self.class.class_eval(source, __FILE__, __LINE__)
          end
          name
        end

        # Firstmatch rules and rules with followed_by: have methods that match them at a position.
        def matches_by_method?(machine)
          return true if @config.backend == :firstmatch
          return false if @lexer.class.__flexr_token_filters || !last_acceptance_input?

          rules = machine.dfa.rule_ids.map { |index| @rules.fetch(index) }
          rules.any?(&:trailing) && rules.none? { |rule| rule.pattern_conditions.any? { |condition| condition&.bol_only } }
        end

        def batch_match(machine, position)
          return scan_last_acceptance(machine, position, @scan_source, acceptance_outcomes(machine)) unless @config.backend == :firstmatch

          match = scan_plain_rules(machine, @lexer.buffer, position)
          @unmatched = true if match.nil?
          match
        end

        def collects_conditions?(machine)
          !@config.options[:allow_empty_match] && %i[auto none].include?(@config.options.fetch(:accel, :auto)) &&
            machine.dfa.rule_ids.none? { |index| @rules.fetch(index).trailing }
        end

        # Start states by the byte before a token, for bytes that settle the left context.
        def starts_after(machine)
          self.class::SHARED_TABLES[:starts][machine] ||= begin
            dfa = machine.dfa
            graph = dfa.left_context
            Array.new(256) do |byte|
              next dfa.start unless dfa.starts

              context = graph ? graph.settled[byte] : Automaton::LeftContext.after(byte)
              dfa.start_for(context) if context
            end
          end
        end

        # The DFA of a machine for each context of after_token: and not_after_token:.
        def filtered_dfas(machine)
          table = @lexer.class.__flexr_token_filters
          self.class::SHARED_TABLES[:filtered][machine] ||= table.masks.each_index.map { |context| table.machine(machine, context).dfa }
        end

        # The context after the token of a rule, by rule index.
        def token_contexts
          self.class::SHARED_TABLES[:contexts] ||= token_types.zip(token_channels).map do |type, channel|
            @lexer.class.__flexr_token_filters.context(type) if type && !channel
          end
        end

        def keywords? = @config.options.key?(:keyword_tables)

        # The keywords among the tokens of a rule, by rule index.
        def keyword_tables
          self.class::SHARED_TABLES[:keywords] ||= token_types.map { |type| @config.options[:keyword_tables][type] if type }.freeze
        end

        # The channels of rules by rule index, or nil for the default channel.
        def token_channels
          self.class::SHARED_TABLES[:channels] ||= @rules.map(&:channel).freeze
        end

        # Types by rule index. A skipped rule has nil, and a rule that needs next_token has false.
        def token_types
          self.class::SHARED_TABLES[:types] ||= @rules.map do |rule|
            next false unless rule.emit? || rule.skip?

            rule.action[1] if rule.emit? && (rule.channel.nil? || @config.token_kind == :struct)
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
