# frozen_string_literal: true

require_relative "action_code"

module Flexr
  module Export
    # Editors have no keyword tables. A rule for each keyword just before the rule of its base token selects the same
    # tokens: it matches only text that the base rule matches whole, and wins the tie.
    module KeywordRules
      module_function

      # The types that only keywords have. A type such as NUMBER for "inf" keeps the look of its other rules.
      def types(parsed)
        actions = ActionCode.new(parsed)
        tables = parsed.config.fetch(:options).fetch(:keyword_tables)
        tables.each_value.flat_map { |table| table.each_value.map(&:first) } -
          parsed.rules.filter_map { |rule| actions.effect(rule)&.token }
      end

      # Returns the specification unchanged if a base rule accepts a keyword only next to a line boundary.
      def expand(parsed, compiled)
        options = parsed.config.fetch(:options)
        rules = parsed.rules.flat_map do |rule|
          table = options.fetch(:keyword_tables)[rule.action[1]] if rule.action.is_a?(Array) && !rule.channel
          words = (table || {}).filter_map do |word, (type, _)|
            accepts = Automaton::KeywordTables.full_acceptances(compiled.machines.fetch(rule.states.first).dfa, word)
            accepted = accepts.find { |acceptance| acceptance.rule_index == rule.index }
            return parsed if accepted && (accepted.bol_only || accepted.end_anchor)

            next unless accepted

            rule.dup.tap do |copy|
              copy.patterns = [::Regexp.new(::Regexp.escape(word))]
              copy.action = [:emit, type]
            end
          end
          [*words, rule]
        end
        parsed.dup.tap do |copy|
          copy.rules = rules.each_with_index.map { |rule, index| rule.dup.tap { |numbered| numbered.index = index } }
          copy.config = parsed.config.merge(options: options.except(:keyword_tables))
        end
      end
    end
  end
end
