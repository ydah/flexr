# frozen_string_literal: true

module Flexr
  module Runtime
    # Rules guarded by after_token:/not_after_token: share the state's DFA.
    # Each scan sees a view of that DFA whose acceptance rows omit the rules
    # the previous default-channel token makes ineligible, so longest match
    # and priority ties run over the eligible rules only. Lexers without
    # filters never load these hooks into their scan paths.
    module TokenFilters
      # Stands for every token type that no filter names.
      OTHER = Object.new.freeze

      # A nil element names the start of input, so token types are Symbols.
      def self.types!(value, name, location: nil)
        return if value.nil?

        types = value.is_a?(Symbol) ? [value] : value
        return types.uniq.freeze if types.is_a?(Array) && !types.empty? && types.all? { |type| type.nil? || type.is_a?(Symbol) }

        invalid!("#{name}: requires a Symbol or a nonempty Array of Symbols and nil", location)
      end

      def self.exclusive!(after_token, not_after_token, location: nil)
        return if after_token.nil? || not_after_token.nil?

        invalid!("after_token: and not_after_token: cannot be used on the same rule", location,
                 help: "keep one list; not_after_token: accepts every type its list leaves out")
      end

      def self.invalid!(message, location, help: nil)
        diagnostic = Diagnostics.error("FLEXR-E018", message, location: location, help: help)
        raise CompileError.new(message, diagnostic: diagnostic)
      end
      private_class_method :invalid!

      def self.filtered?(rule)
        !rule.after_token.nil? || !rule.not_after_token.nil?
      end

      # A nil kind is the start of input; OTHER is any type no filter names.
      def self.eligible?(rule, kind)
        (rule.after_token.nil? || rule.after_token.include?(kind)) && !rule.not_after_token&.include?(kind)
      end

      def self.kinds(rules)
        named = rules.flat_map { |rule| Array(rule.after_token) + Array(rule.not_after_token) }
        [nil, *named.compact.uniq, OTHER]
      end

      class Table
        attr_reader :contexts, :masks, :start

        def self.build(rules)
          filtered = rules.select { |rule| TokenFilters.filtered?(rule) }
          contexts = {}
          masks = []
          signatures = {}
          # Kinds that enable the same filtered rules share one context.
          TokenFilters.kinds(filtered).each do |kind|
            signature = filtered.map { |rule| TokenFilters.eligible?(rule, kind) }
            contexts[kind] = signatures[signature] ||= begin
              mask = []
              rules.each { |rule| mask[rule.index] = !TokenFilters.filtered?(rule) || TokenFilters.eligible?(rule, kind) }
              masks << mask.freeze
              masks.length - 1
            end
          end
          start = contexts.delete(nil)
          other = contexts.delete(OTHER)
          new(contexts.freeze, masks.freeze, start, other)
        end

        def initialize(contexts, masks, start, other, variants = nil)
          @contexts = contexts
          @masks = masks
          @start = start
          @other = other
          @variants = variants || {}.compare_by_identity
          @lock = Mutex.new unless variants
        end

        # Tokens typed nil come from actions without emit:, not from the start of input.
        def context(type) = @contexts.fetch(type, @other)

        def eligible?(context, rule_index) = @masks.fetch(context)[rule_index]

        def machine(base, context)
          variants = @variants[base]
          variants ||= @lock ? @lock.synchronize { @variants[base] ||= variants_for(base) } : variants_for(base)
          variants.fetch(context)
        end

        # Ractors cannot fill a shared cache, so a shareable table carries every variant.
        def shareable(machines)
          variants = {}.compare_by_identity
          machines.each_value { |machine| variants[machine] = variants_for(machine) }
          Ractor.make_shareable(self.class.new(@contexts, @masks, @start, @other, variants))
        end

        private

        def variants_for(machine)
          @masks.map { |mask| filtered_machine(machine, mask) }.freeze
        end

        def filtered_machine(machine, mask)
          dfa = machine.dfa
          return machine if dfa.rule_ids.all? { |index| mask[index] }

          view = (dfa.respond_to?(:backup_memo_states) ? LazyDFAView : DFAView).new(dfa, mask)
          # Whole-token plans and push backup bounds describe the unfiltered rows.
          Automaton::Machine.new(**machine.to_h, dfa: view, whole_tokens: nil, push_backup_bytes: false).freeze
        end
      end

      class DFAView
        attr_reader :accepts, :rule_ids

        def initialize(dfa, mask)
          @dfa = dfa
          @rule_ids = dfa.rule_ids.select { |index| mask[index] }.freeze
          @accepts = accepts_view(dfa.accepts, mask)
          freeze
        end

        def transitions = @dfa.transitions
        def ec = @dfa.ec
        def class_count = @dfa.class_count
        def start = @dfa.start
        def starts = @dfa.starts
        def left_context = @dfa.left_context
        def states = @dfa.states
        def packed = @dfa.packed
        def direct = @dfa.direct
        def context_dependent_end? = @dfa.context_dependent_end?
        def transition(state, byte) = @dfa.transition(state, byte)
        def transition_direct(state, byte) = @dfa.transition_direct(state, byte)
        def start_at(*) = @dfa.start_at(*)
        def start_for(context) = @dfa.start_for(context)

        def respond_to_missing?(name, include_private = false) = @dfa.respond_to?(name, include_private) || super

        def method_missing(name, *, &)
          return super unless @dfa.respond_to?(name)

          @dfa.public_send(name, *, &)
        end

        private

        def accepts_view(rows, mask)
          rows.map { |row| filter_row(row, mask) }.freeze
        end

        def filter_row(row, mask)
          return row if row.empty?

          filtered = row.select { |acceptance| mask[acceptance.rule_index] }
          filtered.size == row.size ? row : filtered.freeze
        end
      end

      # Lazy DFAs add states while scanning, so their rows are filtered on first use.
      class LazyDFAView < DFAView
        class Rows
          include Enumerable

          def initialize(rows, filter)
            @rows = rows
            @filter = filter
            @filtered = []
          end

          def [](state)
            @filtered[state] ||= (row = @rows[state]) && @filter.call(row)
          end

          def fetch(state)
            row = self[state]
            row.nil? ? raise(IndexError, "acceptance row #{state} is out of bounds") : row
          end

          def length = @rows.length
          alias size length

          def each
            return enum_for(__method__) unless block_given?

            length.times { |state| yield self[state] }
          end

          def each_index(&) = length.times(&)
        end

        def backup_memo_states = @dfa.backup_memo_states
        def backup_recovery_states = @dfa.backup_recovery_states

        private

        def accepts_view(rows, mask)
          Rows.new(rows, ->(row) { filter_row(row, mask) })
        end
      end

      class Machines
        def initialize(table, machines, lexer)
          @table = table
          @machines = machines
          @lexer = lexer
        end

        def fetch(state) = @table.machine(@machines.fetch(state), @lexer.__flexr_token_context)

        def [](state)
          machine = @machines[state]
          machine && @table.machine(machine, @lexer.__flexr_token_context)
        end
      end

      module Scanning
        def initialize(lexer)
          super
          table = lexer.class.__flexr_token_filters
          return unless table

          extend(FirstmatchRules)
          @compiled = Automaton::CompiledSpec.new(**@compiled.to_h, machines: Machines.new(table, @compiled.machines, lexer))
        end
      end
      Interpreter.prepend(Scanning) if defined?(Interpreter) && !Runtime.autoload?(:Interpreter)

      # Firstmatch tries rules in order instead of reading DFA acceptances.
      module FirstmatchRules
        private

        def rule_active?(rule)
          super && @lexer.__flexr_token_rule_eligible?(rule.index)
        end
      end

      module Specification
        def rule(pattern, after_token: nil, not_after_token: nil, **, &action)
          return super(pattern, **, &action) if after_token.nil? && not_after_token.nil?

          TokenFilters.exclusive!(after_token, not_after_token)
          filters = {
            after_token: TokenFilters.types!(after_token, :after_token),
            not_after_token: TokenFilters.types!(not_after_token, :not_after_token)
          }
          super(pattern, **, &action)
          __flexr_filter_last_rule!(filters)
        end

        def __flexr_add_generated_rule(definition)
          super
          filters = definition.slice(:after_token, :not_after_token)
          __flexr_filter_last_rule!(filters) unless filters.empty?
        end

        private

        def __flexr_filter_last_rule!(filters)
          __flexr_mutate! do
            rule = @__flexr_rules.last
            filters.each { |name, types| rule[name] = TokenFilters.types!(types, name) }
            TokenFilters.exclusive!(rule.after_token, rule.not_after_token)
          end
          nil
        end

        # Prepending after every other DSL module lets the hooks see the token
        # that keywords, channels, delegation, and indentation finally produce.
        def freeze_specification!
          if @__flexr_rules.any? { |rule| TokenFilters.filtered?(rule) }
            @__flexr_token_filters = Table.build(@__flexr_rules)
            prepend TokenFilters
          end
          super
        end
      end
      DSL.prepend(Specification)

      module SharedArtifacts
        def shareable!(klass)
          super
          table = klass.__flexr_token_filters
          klass.instance_variable_set(:@__flexr_token_filters, table.shareable(klass.__flexr_compiled.machines)) if table
          klass
        end
      end
      Generated.singleton_class.prepend(SharedArtifacts)

      # Indentation adds INDENT or DEDENT just before the next default-channel
      # token, so a scan with a pending layout change reads that type.
      def __flexr_token_context
        context = @__flexr_token_context
        layout = @__flexr_indentation
        return context unless layout && (width = @__flexr_indent_candidate) && @__flexr_indent_brackets.empty?

        level = @__flexr_indent_levels.last
        return context if width == level

        self.class.__flexr_token_filters.context(layout.fetch(width > level ? :indent : :dedent))
      end

      def __flexr_token_rule_eligible?(rule_index)
        table = self.class.__flexr_token_filters
        !table || table.eligible?(__flexr_token_context, rule_index)
      end

      def __flexr_token_filter_machine(state, context = __flexr_token_context)
        machine = self.class.__flexr_compiled.machines.fetch(state)
        table = self.class.__flexr_token_filters
        table ? table.machine(machine, context) : machine
      end

      def seek(position)
        super
        table = self.class.__flexr_token_filters
        @__flexr_token_context = table.start if table
        self
      end

      private

      # Covers construction and push_input; resuming a parent input restores its saved context.
      def reset_input_cursor(...)
        super
        table = self.class.__flexr_token_filters
        @__flexr_token_context = table.start if table
      end

      def execute(rule)
        super
        pending = @pending
        rule = @active_rule || rule # reject! may have selected another rule.
        return unless pending && (!rule.channel || pending.equal?(@__flexr_recovery_token))
        return if __flexr_dropped_newline?(pending)

        __flexr_remember_token(pending)
      end

      # Delegated tokens come out before the parent's own token, so the last queued one counts.
      def finish_delegation
        delegated = !@__flexr_delegation_tokens.empty?
        super
        return unless delegated && !@halted

        __flexr_remember_token(@__flexr_delegated_queue&.last || @pending)
      end

      def handle_unmatched_byte(*arguments)
        token = super
        __flexr_remember_token(token) if token
        token
      end

      # Indentation drops a NEWLINE on a blank line or inside brackets.
      def __flexr_dropped_newline?(token)
        layout = @__flexr_indentation
        return false unless layout && (@__flexr_indent_candidate || !@__flexr_indent_brackets.empty?)

        (token.is_a?(Array) ? token.first : token.type) == layout.fetch(:newline)
      end

      def __flexr_remember_token(token)
        table = self.class.__flexr_token_filters
        return unless table

        @__flexr_token_context = table.context(token.is_a?(Array) ? token.first : token.type)
      end
    end
  end
end
