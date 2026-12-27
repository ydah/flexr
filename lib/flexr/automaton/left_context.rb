# frozen_string_literal: true

module Flexr
  module Automaton
    module LeftContext
      SOURCE_START = 0
      AFTER_LF = 1
      OTHER = 2
      STATES = [SOURCE_START, AFTER_LF, OTHER].freeze

      Graph = Data.define(:transitions, :ec) do
        # For each byte, the state after it if every state leads there, so that no earlier byte matters.
        attr_reader :settled

        def initialize(transitions:, ec:)
          after = transitions.transpose.map { |states| states.first if states.min == states.max }
          @settled = ec.map { |byte_class| after[byte_class] }.freeze
          super(transitions: transitions.map(&:freeze).freeze, ec: ec.freeze)
        end

        def transition(state, byte)
          transitions.fetch(state).fetch(ec.fetch(byte))
        end

        def advance(input, state, starting, ending)
          rows = transitions
          classes = ec
          while starting < ending
            state = rows[state][classes[input.getbyte(starting)]]
            starting += 1
          end
          state
        end
      end

      def self.at(position, bol)
        return SOURCE_START if position.zero?

        bol ? AFTER_LF : OTHER
      end

      def self.after(byte)
        byte == 0x0a ? AFTER_LF : OTHER
      end

      def self.start_at(dfa, input, position, bol)
        graph = dfa.left_context
        context = if graph && input.respond_to?(:left_state_at)
          input.left_state_at(graph, position)
        elsif graph
          graph.advance(input, 0, 0, position)
        else
          at(position, bol)
        end
        dfa.start_for(context)
      end
    end
  end
end
