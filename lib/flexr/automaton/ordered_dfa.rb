# frozen_string_literal: true

require_relative "byte_class_set"

module Flexr
  module Automaton
    # Builds a DFA that selects like the firstmatch backend: the first rule that matches, with the text that Ruby
    # tries first. Each state lists its threads in order of preference up to the first acceptance, so the last
    # acceptance on a path is the token. A longest-match scan loop therefore reads these tables unchanged.
    # An acceptance with $ drops the threads after it only before a line feed. Rules with ^ have their own start state.
    class OrderedDFA
      STATE_LIMIT = 2_000
      OPCODES = %i[accept byte choice loop loop_end line_end].freeze
      LINE_FEED = 0x0a
      # Threads after the first +kept+ ones end before a line feed.
      State = Data.define(:threads, :kept, :labels)
      private_constant :STATE_LIMIT, :OPCODES, :LINE_FEED, :State

      # Returns nil if a rule needs more than its ordered program, or if the tables would be large. The tables of
      # a rule with the replay :folding are for input without the characters in Unicode::CaseFold::FULL.
      def self.build(rules)
        rules = rules.sort_by(&:index)
        new(rules).build if rules.any? && rules.all? { |rule| program?(rule) }
      end

      def self.program?(rule)
        condition, = rule.pattern_conditions
        plan = rule.contextual_patterns&.first
        # Flexr's own matcher selects the text before it checks a final $.
        rule.patterns.one? && !rule.trailing && !rule.after_token && !rule.not_after_token && %i[ruby vendored folding].include?(plan&.replay) &&
          (!condition.end_anchor || (condition.end_anchor == true && plan.replay == :ruby)) &&
          plan.instructions.all? { |kind, *| OPCODES.include?(kind) }
      end
      private_class_method :program?

      def initialize(rules)
        @rules = rules
        @programs = rules.map { |rule| rule.contextual_patterns.first.instructions }
        classes = ByteClassSet.new
        @programs.each { |program| program.each { |kind, lo, hi| classes.add_range(lo, hi) if kind == :byte } }
        @labels = rules.map do |rule|
          Acceptance.new(rule_index: rule.index, pattern_index: 0, bol_only: false, end_anchor: rule.pattern_conditions.first.end_anchor)
        end
        classes.add_range(LINE_FEED, LINE_FEED) if @labels.any?(&:end_anchor)
        @ec, @class_count = classes.build
      end

      def build
        entries = @rules.each_with_index.map { |rule, index| [index, rule.contextual_patterns.first.entry] }
        inline = entries.reject { |index, _| @rules[index].pattern_conditions.first.bol_only }
        # The start states at the start of the input, after a line feed, and after another character.
        starts = [entries, entries, inline].map { |threads| closure(threads) } if inline.length < entries.length
        states = starts ? starts.uniq : [closure(entries)]
        return if states.any? { |state| state.labels.any? }

        ids = states.each_with_index.to_h
        bytes = Array.new(@class_count) { |class_id| @ec.index(class_id) }
        transitions = []
        while (state = states[transitions.length])
          return if states.length > STATE_LIMIT

          transitions << bytes.map do |byte|
            following = closure(targets(byte == LINE_FEED ? state.threads.first(state.kept) : state.threads, byte))
            next if following.threads.empty? && following.labels.empty?

            ids.fetch(following) do
              states << following
              ids[following] = states.length - 1
            end
          end
        end
        Minimizer.minimize(DFA.new(transitions: transitions, accepts: states.map(&:labels), ec: @ec,
                                   class_count: @class_count, start: 0, starts: starts&.map { |state| ids.fetch(state) },
                                   rule_ids: @rules.map(&:index)))
      end

      private

      def targets(threads, byte)
        threads.filter_map do |program, address|
          _, lo, hi, following = @programs[program][address]
          [program, following] if byte.between?(lo, hi)
        end
      end

      # Follows every step that reads no byte. A loop whose body read nothing ends, as in Ruby.
      def closure(threads)
        pending = threads.reverse.map { |program, address| [program, address, []] }
        seen = {}
        active = []
        labels = []
        kept = nil
        while (thread = pending.pop)
          program, address, idle_loops = thread
          next if !address || seen[thread]

          seen[thread] = true
          kind, first, second = @programs[program][address]
          case kind
          when :accept
            label = @labels[program]
            labels |= [label]
            return state(active, kept, labels) unless label.end_anchor

            kept ||= active.uniq.length
          when :line_end then pending << [program, first, idle_loops]
          when :byte then active << [program, address]
          when :choice then pending.push([program, second, idle_loops], [program, first, idle_loops])
          when :loop then pending.push([program, second, idle_loops], [program, first, [*idle_loops, address]])
          when :loop_end
            idle = idle_loops.include?(first)
            pending.push([program, idle ? second : first, idle_loops])
          end
        end
        state(active, kept, labels)
      end

      def state(active, kept, labels)
        threads = active.uniq
        State.new(threads: threads, kept: kept || threads.length, labels: labels)
      end
    end
  end
end
