# frozen_string_literal: true

module Flexr
  module Runtime
    class Buffer
      def tagged_trailing_input?
        eof_loaded? && @source.instance_of?(String) && @source.singleton_methods.empty?
      end
    end

    module TaggedTrailing
      Boundary = Data.define(:rule, :dfa, :body_end, :capture, :snapshot) unless const_defined?(:Boundary, false)
      private_constant :Boundary

      def scan(expected = nil)
        @has_tagged_trailing = @config.backend != :firstmatch && @rules.any?(&:trailing) if @has_tagged_trailing.nil?
        return super unless @has_tagged_trailing
        return super if @config.options[:shortest_states]&.include?(@lexer.state)

        machine = @compiled.machines.fetch(@lexer.state)
        position = @lexer.byte_pos
        return super unless tagged_trailing_applicable?(machine, position)
        return unless @lexer.valid_utf8_at?(position)

        scan_tagged_trailing(machine, position, expected)
      end

      private

      def tagged_trailing_applicable?(machine, position)
        buffer = @lexer.buffer
        return false if @lexer.scan_steps_guarded? || !buffer.tagged_trailing_input?

        text_start = @lexer.more_text_start || position
        return false if buffer.bytesize - position > @lexer.max_lookahead_size ||
          buffer.bytesize - text_start > @lexer.max_token_size

        @tagged_trailing_machines ||= {}
        @tagged_trailing_machines.fetch(machine.dfa) do
          @tagged_trailing_machines[machine.dfa] = machine.dfa.rule_ids.any? { |index| @rules.fetch(index).trailing }
        end
      end

      # Defines scan_tagged_trailing. Standalone lexers embed the generated method instead of the kernel.
      ScanKernel.define(self, :tagged_trailing) if defined?(ScanKernel)

      def start_tagged_trailer(frontier, acceptance, rule, body_end, position, tags)
        dfa = rule.trailing_dfa || trailing_dfa(rule.trailing)
        state = @lexer.__flexr_dfa_start(dfa, body_end, position)
        byte = @lexer.buffer.getbyte(body_end)
        return if dfa.accepts[state].empty? && !(byte && dfa.transition(state, byte))

        bol = @lexer.__flexr_beginning_of_line_at?(body_end, position)
        key = [rule.index, state, bol]
        return if frontier[key]&.body_end == body_end

        capture = rule.capture_patterns&.[](acceptance.pattern_index)
        frontier[key] = Boundary.new(rule: rule, dfa: dfa, body_end: body_end, capture: capture,
                                     snapshot: tags&.snapshot_at(acceptance, body_end))
      end

      def each_body_acceptance(acceptances, cursor, position, buffer, expected)
        acceptances.each do |acceptance|
          rule = @rules.fetch(acceptance.rule_index)
          next if acceptance.bol_only && !@lexer.beginning_of_line?
          next unless @lexer.utf8_boundary?(cursor)
          next if expected && !expected_rule?(rule, expected, buffer, position, cursor)
          next unless acceptance.valid_end_at?(buffer, cursor, @lexer, rule)

          yield acceptance, rule
        end
      end

      def advance_tagged_trailers(frontier, next_frontier, byte)
        next_frontier.clear
        frontier.each do |(index, state, bol), boundary|
          target = boundary.dfa.transition(state, byte)
          next unless target

          key = [index, target, bol]
          previous = next_frontier[key]
          next_frontier[key] = boundary if !previous || boundary.body_end > previous.body_end
        end
      end

      def preferred_tagged_match?(best, rule, body_end, total_end)
        return true if !best || total_end > best.total_end_pos
        return false if total_end < best.total_end_pos || rule.loses_priority_tie?(best.rule)

        !rule.equal?(best.rule) || body_end > best.end_pos
      end

      Interpreter.prepend(self)
    end
  end
end
