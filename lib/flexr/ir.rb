# frozen_string_literal: true

module Flexr
  module IR
    Rule = Struct.new(
      :index, :patterns, :trailing, :action, :states, :bol_only, :end_anchor, :location,
      :pattern_conditions, :trailing_dfa, :channel, :priority, :emits, :capture_patterns, :contextual_patterns,
      :tagged_capture_programs, :after_token, :not_after_token,
      keyword_init: true
    ) do
      def skip?
        action == :skip
      end

      def emit?
        action.is_a?(Array) && action.first == :emit
      end

      remove_method :priority
      def priority
        self[:priority] || 0
      end

      def loses_priority_tie?(other)
        priority < other.priority || (priority == other.priority && index > other.index)
      end
    end

    State = Struct.new(:name, :inclusive, :id, :location, keyword_init: true)

    Spec = Struct.new(
      :class_name, :superclass, :backend, :token_kind, :encoding, :options,
      :declared_tokens, :states, :rules, :eof_rules, :verbatim,
      keyword_init: true
    ) do
      def initial_state
        :initial
      end
    end

    Config = Struct.new(
      :backend, :token_kind, :encoding, :options, :declared_tokens, :states,
      keyword_init: true
    )
  end
end
