# frozen_string_literal: true

module Flexr
  module Source
    module ActionEffects
      Effect = Data.define(:action, :token, :channel, :state_operations)
      STATE_OPERATIONS = {
        push: :push, push_state: :push, pop: :pop, pop_state: :pop,
        begin_state: :begin_state, :state= => :begin_state
      }.freeze

      module_function

      # Only recognize operations whose effects are known. Copy all other actions verbatim.
      def steps(source)
        steps = source.split(/[;\n]/).reject { |statement| statement.strip.empty? }.map do |statement|
          case statement.strip
          when /\Aemit(?:\s+|\(\s*):([a-zA-Z_]\w*)(?:,\s*text)?\s*\)?\z/
            [:emit, ::Regexp.last_match(1).to_sym]
          when "skip" then [:skip]
          when "pop", "pop_state" then [:pop]
          when /\A(push_state|push|begin_state)(?:\s+|\(\s*):([a-zA-Z_]\w*)\s*\)?\z/
            [STATE_OPERATIONS.fetch(::Regexp.last_match(1).to_sym), ::Regexp.last_match(2).to_sym]
          end
        end
        steps if steps.all?
      end

      def for_rule(rule)
        if rule.bind_action
          return unless rule.action_steps

          emission = rule.action_steps.reverse_each.find { |step| %i[emit skip].include?(step.first) }
          operations = rule.action_steps.reject { |step| %i[emit skip].include?(step.first) }
          effect(emission || [:skip], rule.channel, operations)
        elsif rule.action == :skip
          effect([:skip], nil, [])
        elsif rule.action.is_a?(Array)
          effect(rule.action, rule.channel, [])
        else
          effect([:emit, nil], rule.channel, [])
        end
      end

      def effect(emission, channel, operations)
        action, token = emission
        Effect.new(action: action, token: token, channel: (channel if action == :emit),
                   state_operations: operations.map(&:freeze).freeze)
      end
    end
  end
end
