# frozen_string_literal: true

module Flexr
  module Automaton
    class DFA
      def lookahead?
        return false unless context_dependent_end? && defined?(Lookahead)

        accepts.any? { |labels| labels.any? { |label| label.end_anchor.is_a?(Lookahead) } }
      end

      def acceptance_data
        return { accepts: @accepts.map { |labels| labels.map(&:to_a) } } unless lookahead?

        predicates = {}
        rows = accepts.map do |labels|
          labels.map do |label|
            next label.to_a unless label.end_anchor.is_a?(Lookahead)

            index = predicates[label.end_anchor] ||= predicates.length
            [label.rule_index, label.pattern_index, label.bol_only, [index]]
          end
        end
        { accepts: rows, lookaheads: predicates.keys.map(&:to_h) }
      end
    end
  end

  module Generated
    module RegexpTables
      def load_dfa(data)
        if (graph = data[:left_context])
          data = data.merge(left_context: Automaton::LeftContext::Graph.new(**graph))
        end
        if (lookaheads = data[:lookaheads])
          data = data.merge(accepts: Automaton::Lookahead.restore(data.fetch(:accepts), lookaheads))
        end
        super
      end
    end
    singleton_class.prepend(RegexpTables)
  end

  module DSL
    module RegexpRules
      def __flexr_add_generated_rule(definition)
        if (payload = definition[:tagged_capture_program_data])
          programs = payload.map { |data| Generated::TaggedCapturePrograms.load(data) if data }.freeze
          definition = definition.merge(tagged_capture_programs: programs)
        end
        super
      end

      private

      def freeze_compiled!(compiled)
        result = super
        if defined?(Runtime::Lookbehind) &&
            (compiled.machines.any? { |_, machine| machine.dfa.left_context } ||
             compiled.rules.any? { |rule| rule.trailing_dfa&.left_context || rule.contextual_patterns || rule.capture_patterns })
          Runtime::Lookbehind.install(self, compiled)
        end
        result
      end
    end
    prepend RegexpRules
  end
end
