# frozen_string_literal: true

require_relative "../native"

module Flexr
  module Native
    module GeneratorActions
      SIMPLE_EMISSION = /\Aemit :([A-Za-z_]\w*)(?:,\s*(text|true|false|nil|text\.to_f|text\.byteslice\(1\.\.\.-1\)))?\z/
      ACTIONS = {
        nil => [1, nil], "text" => [1, nil], "true" => [2, true], "false" => [2, false],
        "nil" => [2, nil], "text.to_f" => [3, nil], "text.byteslice(1...-1)" => [4, nil]
      }.freeze
      private_constant :ACTIONS, :SIMPLE_EMISSION

      private

      def generated_action_source(parsed, indent)
        source = super
        options = parsed.config.fetch(:options, {})
        return source unless parsed.config.fetch(:token_kind) == :array && parsed.states.size == 1 &&
          parsed.rules.size <= 64 && parsed.rules.none?(&:channel) && parsed.config.fetch(:eof_rules).empty? &&
          !options[:keyword_tables] && !options[:indentation]

        actions = parsed.rules.map { |rule| native_action(rule) }
        return source unless actions.all?

        rows = actions.map { |action| "#{action.inspect}.freeze" }.join(", ")
        "#{source}#{indent}FLEXR_NATIVE_ACTIONS = [#{rows}].freeze\n#{indent}private_constant :FLEXR_NATIVE_ACTIONS\n"
      end

      def native_action(rule)
        return [0, nil, nil] if rule.action == :skip
        return [1, rule.action[1], nil] if rule.action.is_a?(Array) && rule.action.first == :emit
        return unless rule.bind_action && !rule.reads_locals

        body = inline_simple_action(rule.action_source)
        match = SIMPLE_EMISSION.match(body) if body
        return unless match

        opcode, value = ACTIONS.fetch(match[2])
        [opcode, match[1].to_sym, value]
      end
    end

    private_constant :GeneratorActions
    Generator.prepend(GeneratorActions)
  end
end
