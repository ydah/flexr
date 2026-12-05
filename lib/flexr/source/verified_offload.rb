# frozen_string_literal: true

require_relative "semantic_diff"
require_relative "../skeleton"

module Flexr
  module Source
    class VerifiedOffload
      MAX_STATES = 32
      MAX_SOURCE_BYTES = 4096
      MAX_RANGES = 1024
      VERIFY_STATES = 4096

      class Unsupported < StandardError; end
      private_constant :Unsupported

      def initialize(dfa)
        @dfa = dfa
        @utf8 = Automaton::UTF8.rows(Encoding::UTF_8)
        @continuations = {}
      end

      def plan(byte)
        initial = lead_edges(@dfa.start, byte)
        return if initial.empty?

        @graph = {}
        initial.each { |_, _, state| visit(state) }
        winners = @graph.keys.filter_map { |state| @dfa.accepts[state].first&.rule_index }.uniq
        return unless winners.one?

        @destinations = @graph.transform_values { |edges| targets(edges) }
        @reachability = {}
        @expressions = {}
        @starts = targets(initial)
        branches = alternatives(initial) { |destination| expression(destination) }
        return if branches.empty?

        regexp = ::Regexp.new(checked(branches.join("|")), ::Regexp::FIXEDENCODING).freeze
        return unless ::Regexp.linear_time?(regexp) && verified?(regexp, byte)

        Automaton::WholeToken.new(regexp: regexp, rule_index: winners.first).freeze
      rescue Unsupported, CompileError, ::RegexpError
        nil
      end

      private

      def visit(state)
        return if @graph.key?(state)
        raise Unsupported if @graph.size >= MAX_STATES

        edges = []
        256.times do |byte|
          lead_edges(state, byte).each { |first, last, target| add_range(edges, first, last, target) }
          raise Unsupported if edges.size > MAX_RANGES
        end
        @graph[state] = edges
        targets(edges).each { |destination| visit(destination) }
      end

      def lead_edges(state, byte)
        following = @utf8[0][byte]
        return [] unless following && (destination = @dfa.transition(state, byte))
        return [[byte, byte, destination]] if following.zero?

        remaining = if byte < 0xe0
          1
        elsif byte < 0xf0
          2
        else
          3
        end
        prefix = (byte & (0x7f >> (remaining + 1))) << (remaining * 6)
        continuation_edges(destination, following).map { |first, last, target| [prefix + first, prefix + last, target] }
      end

      def continuation_edges(state, remaining)
        @continuations[[state, remaining]] ||= begin
          raise Unsupported if @dfa.accepts[state].any?

          ranges = []
          @utf8[remaining].each_with_index do |following, byte|
            next unless following && (destination = @dfa.transition(state, byte))

            suffix = byte & 0x3f
            if following.zero?
              add_range(ranges, suffix, suffix, destination)
            else
              prefix = suffix << (following * 6)
              continuation_edges(destination, following).each do |first, last, target|
                add_range(ranges, prefix + first, prefix + last, target)
              end
            end
            raise Unsupported if ranges.size > MAX_RANGES
          end
          ranges
        end
      end

      def add_range(ranges, first, last, target)
        if (previous = ranges.last) && previous[1] + 1 == first && previous[2] == target
          previous[1] = last
        else
          ranges << [first, last, target]
        end
      end

      def targets(edges)
        edges.map(&:last).uniq
      end

      def reachable(state)
        @reachability[state] ||= begin
          result = [state]
          seen = { state => true }
          result.each do |node|
            @destinations.fetch(node).each do |target|
              next if seen.key?(target)

              seen[target] = true
              result << target
            end
          end
          result
        end
      end

      def expression(state)
        @expressions.fetch(state) do
          component = reachable(state).select { |target| reachable(target).include?(state) }
          @expressions[state] = if component.length == 1 && !@destinations.fetch(state).include?(state)
            accepting_choice(state, alternatives(@graph.fetch(state)) { |target| expression(target) })
          else
            cycle_expression(state, component)
          end
        end
      end

      def cycle_expression(entry, component)
        entries = @starts & component
        (@graph.keys - component).each { |state| entries |= @destinations.fetch(state) & component }
        raise Unsupported unless entries == [entry]

        cycle = [entry]
        cycle.each do |state|
          following = @destinations.fetch(state) & component
          raise Unsupported unless following.one?
          break if following.first == entry

          cycle << following.first
        end
        raise Unsupported unless cycle.size == component.size

        repeating = +""
        tail = nil
        cycle.reverse_each do |state|
          edges = @graph.fetch(state)
          repeat, exits = edges.partition { |_, _, target| component.include?(target) }
          step = character_class(repeat)
          branches = alternatives(exits) { |target| expression(target) }
          branches << "#{step}#{tail}" if tail
          tail = accepting_choice(state, branches)
          repeating.prepend(step)
        end
        return unless tail

        # Start and end a full iteration at its entry. The suffix cannot complete that same iteration.
        checked("(?:#{repeating})*#{tail}")
      end

      def alternatives(edges)
        edges.group_by(&:last).filter_map do |target, ranges|
          tail = yield target
          checked("#{character_class(ranges)}#{tail}") if tail
        end
      end

      def accepting_choice(state, branches)
        accepting = !@dfa.accepts[state].empty?
        return accepting ? "" : nil if branches.empty?

        checked("(?:#{branches.join('|')})#{'?' if accepting}")
      end

      def character_class(ranges)
        source = ranges.map do |first, last, _|
          start = "\\u{#{first.to_s(16)}}"
          first == last ? start : "#{start}-\\u{#{last.to_s(16)}}"
        end.join
        checked("[#{source}]")
      end

      def checked(source)
        raise Unsupported if source.bytesize > MAX_SOURCE_BYTES

        source
      end

      def verified?(regexp, byte)
        encoding = Encoding::UTF_8
        rules = [IR::Rule.new(index: 0, patterns: [regexp], action: %i[emit TOKEN], states: [:initial])]
        state = IR::State.new(name: :initial, inclusive: true, id: 0)
        spec = IR::Spec.new(class_name: "Offload", backend: :firstmatch, token_kind: :array, encoding: encoding,
                            options: { max_dfa_states: VERIFY_STATES }, declared_tokens: [:TOKEN],
                            states: { initial: state }, rules: rules, eof_rules: {})
        reference = restricted_dfa(byte)
        return false if Automaton::Analysis.backup_memo_states(reference).any?

        projection = Automaton::Compiler.new(spec, retain_firstmatch_order: true).compile
        machine = Automaton::Machine.new(dfa: reference, state_name: :initial)
        original = Automaton::CompiledSpec.new(machines: { initial: machine }, rules: projection.rules, states: [:initial])
        effect = ActionEffects.effect(%i[emit TOKEN], nil, [])
        options = { encoding: encoding, options: {}, inclusive_states: [:initial], effects: { 0 => effect } }
        left = SemanticDiff::Input.new(compiled: original, backend: :table, **options)
        right = SemanticDiff::Input.new(compiled: projection, backend: :firstmatch, **options)
        result = SemanticDiff.new(left, right, limit: VERIFY_STATES).states.first.result
        result.status == :equal && matches_witnesses?(regexp, original, reference)
      end

      def restricted_dfa(byte)
        index = @dfa.ec.fetch(byte)
        classes = @dfa.class_count
        ec = @dfa.ec.dup
        ec[byte] = classes
        states = [@dfa.transition(@dfa.start, byte)]
        ids = { states.first => 0 }
        transitions = []
        states.each do |state|
          row = @dfa.transitions.fetch(state)
          remapped = (row + [row.fetch(index)]).map do |target|
            next unless target
            ids.fetch(target) do
              raise Unsupported if states.size >= VERIFY_STATES

              states << target
              ids[target] = states.size - 1
            end
          end
          transitions << remapped
        end
        start = transitions.size
        transitions << Array.new(classes + 1).tap { |row| row[classes] = 0 }
        accepts = states.map { |state| @dfa.accepts.fetch(state).empty? ? [] : [[0, 0, false, nil]] }
        Automaton::DFA.new(transitions: transitions, accepts: accepts << [], ec: ec, class_count: classes + 1, start: start, rule_ids: [0])
      end

      def matches_witnesses?(regexp, compiled, dfa)
        return false unless defined?(::StringScanner)

        witnesses = Skeleton.new(compiled, encoding: Encoding::UTF_8).report.fetch(:cases).map { |item| item.fetch(:input) }
        random = Random.new(17)
        samples = Array.new(64) { witnesses.sample(random: random) + witnesses.sample(random: random) }
        (witnesses + samples).all? do |text|
          state = dfa.start
          ending = nil
          text.each_byte.with_index(1) do |byte, offset|
            state = dfa.transition(state, byte)
            break unless state

            ending = offset unless dfa.accepts[state].empty?
          end
          ::StringScanner.new(text).skip(regexp) == ending
        end
      end
    end
  end
end
