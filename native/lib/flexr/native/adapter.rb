# frozen_string_literal: true

module Flexr
  module Native
    class Cursor
      MAX_CELLS = 1_048_576
      RULE_MASK = 0xffff_ffff

      def self.build(lexer)
        klass = lexer.class
        config = klass.__flexr_config
        return unless config.options.fetch(:accel, :auto) == :auto && config.backend != :firstmatch &&
          !config.options[:allow_empty_match] && !config.options[:shortest_states] &&
          !config.options[:input_stack] && !config.options[:reject] && Runtime::Boundary.standard_lexer?(klass)

        compiled = klass.__flexr_runtime_compiled
        return unless compiled.machines.size == 1

        machine = compiled.machines.fetch(:initial)
        return if machine.whole_tokens || machine.backup_memo_states

        dfa = machine.dfa
        return if dfa.respond_to?(:backup_memo_states) || dfa.starts || dfa.context_dependent_end? ||
          dfa.states * dfa.class_count > MAX_CELLS
        return if dfa.accepts.any? { |entries| entries.any? { |acceptance| acceptance.bol_only || acceptance.end_anchor } }
        return if dfa.rule_ids.any? do |rule_id|
          rule = compiled.rules.fetch(rule_id)
          rule.trailing || rule.capture_patterns || rule.contextual_patterns ||
            rule.after_token || rule.not_after_token
        end

        transitions = dfa.direct&.fetch(:nxt) || dfa.transitions.flat_map { |row| row.map { |target| target || -1 } }
        winners = dfa.accepts.map { |row| row.first&.rule_index || -1 }
        table = Table.new(dfa.states, dfa.class_count, dfa.start, dfa.ec.pack("L<*"), transitions.pack("L<*"), winners.pack("L<*"))
        new(table, compiled.rules)
      end

      def initialize(table, rules)
        @table = table
        @rules = rules
        @match = Runtime::Match.new
      end

      def materialize(source, actions)
        @table.materialize(source, actions)
      end

      def scan(source, position)
        packed = @table.scan(source, position)
        return unless packed

        @match.rule = @rules.fetch(packed & RULE_MASK)
        @match.start_pos = position
        @match.end_pos = @match.total_end_pos = packed >> 32
        @match
      end
    end

    module Initialize
      def initialize(...)
        super
        source = @__flexr_stable_scan_source
        return unless Native.enabled? && source.instance_of?(String) && source.singleton_methods.empty? &&
          @valid_utf8_input && !__flexr_recovers_unmatched? && !token_limit_required? && !scan_steps_guarded?

        # Extending the scanner would disable Ruby batching even when no C batch is available.
        return if @generated_loop && !self.class.const_defined?(:FLEXR_NATIVE_ACTIONS, false)

        @__flexr_native_cursor = Cursor.build(self)
        return unless @__flexr_native_cursor && @generated_scanner

        extend GeneratedScan
      end

      attr_reader :__flexr_native_cursor
    end

    module GeneratedScan
      def tokens(channels: :default)
        return super unless channels == :default && (actions = native_batch_actions)

        batch = @__flexr_native_cursor.materialize(@__flexr_stable_scan_source, actions)
        return super unless batch

        result, last_start, cached_text = batch
        finish_native_batch(last_start, cached_text, result)
        result
      end

      private

      def scan_one
        return super unless native_scan_ready? && !@__flexr_parser_context

        @__flexr_native_cursor.scan(@__flexr_stable_scan_source, @position)
      end

      def native_scan_ready?
        Native.enabled? && @__flexr_stable_scan_source && @valid_utf8_input &&
          !__flexr_recovers_unmatched? && !token_limit_required? && !scan_steps_guarded?
      end

      def native_batch_actions
        return if $VERBOSE || @position != 0 || @halted || @pending || @more_start || @more_requested || @__flexr_input_frames ||
          @__flexr_pending_inputs || @__flexr_parser_context || !native_scan_ready? ||
          @__flexr_stable_scan_source.empty?
        return unless self.class.const_defined?(:FLEXR_NATIVE_ACTIONS, false)
        return unless singleton_class.ancestors[1, 2] == [GeneratedScan, self.class] &&
          singleton_class.instance_methods(false).empty? && singleton_class.private_instance_methods(false).empty? &&
          Runtime::Boundary.standard_lexer?(self.class)
        return unless String.instance_method(:to_f).source_location.nil? && String.instance_method(:byteslice).source_location.nil?

        self.class.const_get(:FLEXR_NATIVE_ACTIONS, false)
      end

      def finish_native_batch(last_start, cached_text, result)
        @position = @match_end = @__flexr_stable_scan_source.bytesize
        @match_start = @text_start = last_start
        @matched = nil
        if @simple_location_input
          @line = @text_line = 1
          @column = @position + 1
          @text_column = @text_start + 1
        else
          @text_line, @text_column = location_after(0, @text_start, line: 1, column: 1)
          @line, @column = location_after(@text_start, @position, line: @text_line, column: @text_column)
        end
        @bol = @__flexr_stable_scan_source.getbyte(@position - 1) == 0x0a
        @matched = result.last[1] if cached_text
      end
    end

    module InterpreterScan
      def initialize(lexer)
        super
        @native_cursor = lexer.__flexr_native_cursor
      end

      private

      def scan_fixed_source(machine, position, source)
        return super unless @native_cursor && Native.enabled? && !@lexer.__flexr_recovers_unmatched?

        @native_cursor.scan(source, position)
      end
    end

    private_constant :Cursor, :GeneratedScan, :Initialize, :InterpreterScan

    Runtime.prepend(Initialize)
    Runtime::Interpreter.prepend(InterpreterScan)
  end
end
