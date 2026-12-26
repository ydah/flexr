# frozen_string_literal: true

require_relative "../automaton/token_diff"
require_relative "action_effects"

module Flexr
  module Source
    class SemanticDiff
      Input = Data.define(:compiled, :backend, :rules, :encoding, :options, :inclusive_states, :effects, :keyword_effects,
                          :reject_states) do
        def self.from_source(parsed:, compiled:, backend:, values: true)
          config = parsed.config
          inclusive_states = parsed.states.filter_map { |name, state| name if state.fetch(:inclusive) }
          effects = parsed.rules.to_h { |rule| [rule.index, ActionEffects.for_rule(rule, values: values)] }
          new(compiled: compiled, backend: backend, encoding: config.fetch(:encoding), options: config.fetch(:options, {}),
              inclusive_states: inclusive_states, effects: effects, reject_states: parsed.reject_states)
        end

        def self.from_lexer(lexer, ordered: true)
          raise ArgumentError, "expected a Flexr::Lexer class" unless lexer.is_a?(Class) && lexer <= Lexer

          compiled = lexer.compile!
          spec = lexer.__flexr_spec
          if ordered && spec.backend == :firstmatch
            spec.rules = spec.rules.map do |rule|
              rule.dup.tap do |copy|
                copy.contextual_patterns = nil
                copy.capture_patterns = nil
              end
            end
            compiled = Automaton::Compiler.new(spec, retain_firstmatch_order: true).compile(diagnostics: false)
          end
          effects = compiled.rules.to_h do |rule|
            effect = if rule.skip?
              ActionEffects.effect([:skip], nil, [])
            elsif rule.emit?
              ActionEffects.effect(rule.action, rule.channel, [])
            end
            [rule.index, effect]
          end
          inclusive_states = spec.states.values.filter_map { |state| state.name if state.inclusive }
          reject_states = spec.options[:reject_states] || (spec.states.keys if spec.options[:reject])
          new(compiled: compiled, backend: spec.backend, encoding: spec.encoding, options: spec.options,
              inclusive_states: inclusive_states, effects: effects, reject_states: reject_states)
        end

        def initialize(compiled:, backend:, encoding:, options:, inclusive_states:, effects:, reject_states: nil)
          rules = prepare_trailing(compiled.rules, encoding, options.slice(:unicode, :max_backreference_expansion))
          super(compiled: compiled, backend: backend, rules: rules, encoding: encoding, options: options,
                inclusive_states: inclusive_states, effects: effects, keyword_effects: remaps(rules, options, effects),
                reject_states: reject_states&.map(&:to_sym)&.freeze)
        end

        def filtered_rules = rules.select { |rule| Runtime::TokenFilters.filtered?(rule) }

        # A mask keeps the rules eligible after a previous token kind; nil compares every rule.
        def side(name, ordered: true, mask: nil)
          if ordered && backend == :firstmatch
            inclusive = inclusive_states.include?(name)
            active = rules.select { |rule| rule.states.include?(name) || (inclusive && rule.states.include?(:initial)) }
            active.select! { |rule| mask[rule.index] } if mask
            Automaton::TokenDiff::FirstmatchSide.new(rules: active.sort_by(&:index), effects: effects, keyword_effects: keyword_effects)
          else
            dfa = compiled.machines.fetch(name).dfa
            dfa = Runtime::TokenFilters::DFAView.new(dfa, mask) if mask && !dfa.rule_ids.all? { |index| mask[index] }
            Automaton::TokenDiff::Side.new(dfa: dfa, rules: rules, effects: effects, keyword_effects: keyword_effects,
                                          allow_empty_match: options[:allow_empty_match] == true,
                                          shortest: options[:shortest_states]&.include?(name) == true)
          end
        end

        private

        def prepare_trailing(rules, encoding, pattern_options)
          trailing = {}
          rules.map do |rule|
            next rule unless rule.trailing && !rule.trailing_dfa

            dfa = trailing[rule.trailing] ||= Flexr.compile_pattern(rule.trailing, encoding: encoding, options: pattern_options)
            rule.dup.tap { |copy| copy.trailing_dfa = dfa }
          rescue CompileError => e
            e.diagnostic.location ||= rule.location if e.diagnostic
            raise
          end
        end

        def remaps(rules, options, effects)
          tables = options.fetch(:keyword_tables, {})
          rules.each_with_object({}) do |rule, result|
            next unless rule.emit? && !rule.channel

            effect = effects.fetch(rule.index)
            table = tables[effect&.token]
            next unless table

            result[rule.index] = table.transform_values { |(type, _)| effect.with(token: type) }
          end
        end
      end

      # kind is :start, :token with a type, or :other for every type no filter names.
      PreviousToken = Data.define(:kind, :token) do
        def self.for(kind)
          return new(kind: :start, token: nil) if kind.nil?
          return new(kind: :other, token: nil) if kind.equal?(Runtime::TokenFilters::OTHER)

          new(kind: :token, token: kind)
        end
      end

      # previous_token is nil unless a side filters rules by the previous token.
      StateResult = Data.define(:state, :result, :previous_token) do
        def initialize(state:, result:, previous_token: nil)
          super
        end
      end

      def initialize(left, right, limit:)
        @left = left
        @right = right
        @limit = limit
      end

      def states(names = @left.compiled.states | @right.compiled.states)
        reason = incomparable_reason
        filtered = @left.filtered_rules + @right.filtered_rules
        kinds = Runtime::TokenFilters.kinds(filtered) unless filtered.empty?
        names.flat_map do |name|
          state_reason = reason || reject_reason(name)
          next StateResult.new(state: name, result: compare_state(name, state_reason)) unless kinds

          kinds.map do |kind|
            masks = [@left, @right].map { |input| filter_mask(input, kind) }
            StateResult.new(state: name, result: compare_state(name, state_reason, masks), previous_token: PreviousToken.for(kind))
          end
        end
      end

      private

      def compare_state(name, reason, masks = [nil, nil])
        if !@left.compiled.machines.key?(name)
          different_state("state is absent on the left")
        elsif !@right.compiled.machines.key?(name)
          different_state("state is absent on the right")
        elsif reason
          Automaton::TokenDiff::Result.new(status: :inconclusive, input: nil, offset: nil, left: nil, right: nil, reason: reason)
        else
          left, right = [@left, @right].zip(masks).map { |input, mask| input.side(name, mask: mask) }
          Automaton::TokenDiff.compare(left, right, encoding: @left.encoding, limit: @limit)
        end
      end

      def filter_mask(input, kind)
        input.rules.each_with_object([]) do |rule, mask|
          mask[rule.index] = !Runtime::TokenFilters.filtered?(rule) || Runtime::TokenFilters.eligible?(rule, kind)
        end
      end

      def different_state(reason)
        Automaton::TokenDiff::Result.new(status: :different, input: nil, offset: nil, left: nil, right: nil, reason: reason)
      end

      # A rejected match continues with a lower-ranked candidate, so the DFA
      # acceptances alone do not determine the selected rule.
      def reject_reason(name)
        "a rule in this state can call reject!" if [@left, @right].any? { |input| input.reject_states&.include?(name) }
      end

      def incomparable_reason
        return "input encodings differ" unless @left.encoding == @right.encoding
        nil
      end
    end
  end
end
