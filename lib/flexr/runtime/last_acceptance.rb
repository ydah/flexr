# frozen_string_literal: true

module Flexr
  module Runtime
    # Anchors, lookaround, and trailing context need conditions at the end of
    # a match. The longest match wins, so this scan checks only the last
    # accepting state. The full scan handles a failed condition and a body
    # whose trailing context can start at the next byte.
    module LastAcceptance
      # The rule of a state without conditions, whether other rules have them, and the DFAs of trailing contexts.
      Outcome = Struct.new(:rule, :conditional, :trailers) unless const_defined?(:Outcome, false)
      private_constant :Outcome

      def scan(expected = nil)
        @last_acceptance_input = last_acceptance_input? if @last_acceptance_input.nil?
        return super if expected || !@last_acceptance_input

        machine = @compiled.machines.fetch(@lexer.state)
        position = @lexer.byte_pos
        return super if fast_path?(machine) || @lexer.scan_steps_guarded? || @lexer.token_limit_required? ||
          @scan_source.bytesize - position > @lexer.max_lookahead_size || position >= @scan_source.bytesize

        outcomes = acceptance_outcomes(machine)
        (scan_last_acceptance(machine, position, @scan_source, outcomes) if outcomes) || super
      end

      private

      # Defines scan_last_acceptance. Standalone lexers embed the generated method instead of the kernel.
      ScanKernel.define(self, :last_acceptance) if defined?(ScanKernel)

      # The general scan checks character boundaries in invalid input and applies explicit acceleration.
      def last_acceptance_input?
        return false if !@scan_source || @config.backend == :firstmatch || @config.options[:allow_empty_match]

        %i[auto none].include?(@config.options.fetch(:accel, :auto)) && @lexer.instance_variable_get(:@valid_utf8_input) ? true : false
      end

      # Outcomes by state, or nil for a machine with captures.
      def acceptance_outcomes(machine)
        return @acceptance_outcomes if @acceptance_outcomes_machine.equal?(machine)

        tables = (@acceptance_outcome_tables ||= {}.compare_by_identity)
        @acceptance_outcomes = tables.fetch(machine) do
          dfa = machine.dfa
          next tables[machine] = nil if dfa.rule_ids.any? { |index| @rules.fetch(index).capture_patterns }

          tables[machine] = Hash.new { |outcomes, state| outcomes[state] = acceptance_outcome(dfa.accepts[state]) }
        end
        @acceptance_outcomes_machine = machine
        @acceptance_outcomes
      end

      def acceptance_outcome(acceptances)
        trailing, others = acceptances.partition { |acceptance| @rules.fetch(acceptance.rule_index).trailing }
        conditional = others.any? { |acceptance| acceptance.bol_only || acceptance.end_anchor }
        trailers = trailing.map do |acceptance|
          rule = @rules.fetch(acceptance.rule_index)
          rule.trailing_dfa || trailing_dfa(rule.trailing)
        end
        Outcome.new(others.first && @rules.fetch(others.first.rule_index), conditional, (trailers unless trailers.empty?))
      end

      def trailer_starts?(trailers, source, body_end, position)
        byte = source.getbyte(body_end)
        trailers.any? do |dfa|
          state = @lexer.__flexr_dfa_start(dfa, body_end, position)
          !dfa.accepts[state].empty? || (byte && dfa.transition(state, byte))
        end
      end

      Interpreter.prepend(self)
    end
  end
end
