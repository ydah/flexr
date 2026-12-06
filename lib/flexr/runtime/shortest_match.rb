# frozen_string_literal: true

module Flexr
  module Runtime
    module ShortestMatch
      UTF8_ROWS = Automaton::UTF8.rows(Encoding::UTF_8).each(&:freeze).freeze unless const_defined?(:UTF8_ROWS, false)

      def scan(expected = nil)
        return super unless @config.options[:shortest_states]&.include?(@lexer.state)

        start = @lexer.byte_pos
        return unless @lexer.valid_utf8_at?(start)

        scan_shortest(@compiled.machines.fetch(@lexer.state).dfa, start, expected)
      end

      # Defines scan_shortest and shortest_trailing_length. Standalone lexers embed the generated methods.
      ScanKernel.define(self, :shortest) if defined?(ScanKernel)

      private

      def shortest_acceptance(acceptances, ending, start, buffer, expected, tracker)
        acceptances.each do |acceptance|
          next if acceptance.bol_only && !@lexer.beginning_of_line?
          next unless @lexer.utf8_boundary?(ending)

          rule = @rules.fetch(acceptance.rule_index)
          next if expected && !expected_rule?(rule, expected, buffer, start, ending)
          next unless acceptance.valid_end_at?(buffer, ending, @lexer, rule)

          trailing = shortest_trailing_length(rule, buffer, ending)
          next unless trailing

          ensure_token_size!(ending, start, rule: rule)
          match = reusable_match(rule, start, ending, ending + trailing)
          match.capture = rule.capture_patterns&.[](acceptance.pattern_index)
          tracker&.remember(acceptance, ending)
          @lexer.instance_variable_get(:@flexr_trace)&.select_shortest(match, expected)
          return tracker ? tracker.finish(match, buffer) : match
        end
        nil
      end

      module RecognizerPolicy
        def initialize(compiled, config, state)
          @shortest_match = config.options[:shortest_states]&.include?(state)
          @shortest_allows_empty = config.options[:allow_empty_match] if @shortest_match
          super
        end

        def match(input, offset)
          return super unless @shortest_match && input.is_a?(String) && offset.is_a?(Integer) && offset.between?(0, input.bytesize)
          return if offset == input.bytesize

          walk(@dfa, input, offset) do |rule, ending|
            next if ending == offset && !@shortest_allows_empty
            next unless shortest_boundary?(input, ending)

            trailer = @trailing[rule]
            next if trailer && !shortest_trailer?(trailer, input, ending)

            identity = @identities.fetch(rule)
            return block_given? ? yield(identity, ending) : [identity, ending]
          end
          nil
        end

        private

        def shortest_boundary?(input, ending)
          !@utf8 || !continuation?(input.getbyte(ending))
        end

        def shortest_trailer?(dfa, input, start)
          walk(dfa, input, start) { |_, ending| return true if shortest_boundary?(input, ending) }
          false
        end
      end
      private_constant :RecognizerPolicy

      Interpreter.prepend(self)
      Recognizer.prepend(RecognizerPolicy)
    end
  end
end
