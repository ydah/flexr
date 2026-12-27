# frozen_string_literal: true

require_relative "../generated/regexp_extensions" unless defined?(Flexr::Generated::RegexpTables)

module Flexr
  module Runtime
    module Lookbehind
      def self.graphs(compiled)
        machines = compiled.machines.values.map { |machine| machine.dfa.left_context }
        trailing = compiled.rules.map { |rule| rule.trailing_dfa&.left_context }
        predicates = contextual_patterns(compiled).flat_map do |pattern|
          pattern.instructions.filter_map do |kind, first, _, graph|
            next graph if kind == :context_predicate

            first.left_context if kind == :span
          end
        end
        (machines + trailing + predicates).compact.uniq(&:object_id)
      end

      def self.contextual_patterns(compiled)
        compiled.rules.flat_map do |rule|
          (Array(rule.contextual_patterns) + Array(rule.capture_patterns)).select { |pattern| pattern.respond_to?(:instructions) }
        end.uniq(&:object_id)
      end

      # A rule keeps history for Ruby even when its DFA drops the lookbehind of a branch that never matches.
      def self.needed?(compiled)
        !graphs(compiled).empty? || contextual_patterns(compiled).any?(&:history_bytes)
      end

      def self.install(klass, compiled)
        klass.include(self) if needed?(compiled)
      end

      private

      def reset_input_cursor(input, encoding)
        super
        @buffer.extend(History)
        compiled = self.class.__flexr_compiled
        bytes = Lookbehind.contextual_patterns(compiled).filter_map(&:history_bytes).max
        live = input.is_a?(String) && !@buffer.source.frozen?
        @buffer.initialize_left_context(Lookbehind.graphs(compiled), bytes, live: live)
      end

      def update_position
        super
        @buffer.commit_left_context(@position)
      end

      module History
        Prefix = Struct.new(:base_state, :committed, :committed_state, :cursor, :state)

        def initialize_left_context(graphs, replay_bytes, live:)
          @live_left_input = live
          @replay_bytes = replay_bytes
          @replay_prefix = "".b if replay_bytes
          @left_prefixes = {}.compare_by_identity
          @left_commit = 0
          graphs.each { |graph| @left_prefixes[graph] = Prefix.new(0, 0, 0, 0, 0) }
        end

        def left_state_at(graph, ending)
          settled = graph.settled[getbyte(ending - 1)] if ending > base_offset
          return settled if settled

          prefix = @left_prefixes.fetch(graph)
          return graph.advance(self, prefix.base_state, base_offset, ending) if @live_left_input
          if ending < prefix.cursor
            save_left_state(graph, prefix) if prefix.committed < @left_commit && @left_commit <= ending
            return rewound_left_state(graph, prefix, ending)
          end

          prefix.state = graph.advance(stable_source || self, prefix.state, prefix.cursor, ending)
          prefix.cursor = ending
          if ending == @left_commit
            prefix.committed_state = prefix.state
            prefix.committed = ending
          end
          prefix.state
        end

        # The state is saved by the first query that needs it, which is usually the start of the next scan.
        def commit_left_context(ending)
          @left_commit = ending
        end

        def save_left_state(graph, prefix)
          prefix.committed_state = rewound_left_state(graph, prefix, @left_commit)
          prefix.committed = @left_commit
        end

        def rewound_left_state(graph, prefix, ending)
          return graph.advance(self, prefix.committed_state, prefix.committed, ending) if
            prefix.committed.between?(base_offset, ending)

          graph.advance(self, prefix.base_state, base_offset, ending)
        end

        def left_bytes_at(ending, count)
          starting = [ending - count, 0].max
          retained = [starting, base_offset].max
          bytes = byteslice(retained, ending - retained).b
          return bytes if starting >= base_offset

          @replay_prefix.byteslice(-(base_offset - starting)..) + bytes
        end

        def relex_left_context(ending)
          states = @left_prefixes.keys.map { |graph| left_state_at(graph, ending) }.freeze
          bytes = left_bytes_at(ending, @replay_bytes).freeze if @replay_bytes
          [states, bytes].freeze
        end

        def restore_relex_left_context(ending, states)
          @left_commit = ending
          @left_prefixes.each_key.with_index do |graph, index|
            state = states.fetch(index)
            @left_prefixes[graph] = Prefix.new(0, ending, state, ending, state)
          end
        end

        def discard_before(position)
          ending = [position, bytesize].min
          if ending > base_offset
            @replay_prefix = left_bytes_at(ending, @replay_bytes) if @replay_bytes
            @left_prefixes.each do |graph, prefix|
              prefix.base_state = left_state_at(graph, ending)
              next unless prefix.cursor < ending

              prefix.cursor = ending
              prefix.state = prefix.base_state
            end
          end
          super
        end
      end
    end
  end
end
