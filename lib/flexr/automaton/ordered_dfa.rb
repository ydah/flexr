# frozen_string_literal: true

require_relative "byte_class_set"

module Flexr
  module Automaton
    # Builds a DFA that selects like the firstmatch backend: the first rule that matches, with the text that Ruby
    # tries first. Each state lists its threads in order of preference up to the first acceptance, so the last
    # acceptance on a path is the token. A longest-match scan loop therefore reads these tables unchanged.
    class OrderedDFA
      STATE_LIMIT = 2_000
      OPCODES = %i[accept byte choice loop loop_end].freeze
      private_constant :STATE_LIMIT, :OPCODES

      # Returns nil if a rule needs more than its ordered program, or if the tables would be large.
      def self.build(rules)
        rules = rules.sort_by(&:index)
        new(rules).build if rules.any? && rules.all? { |rule| program?(rule) }
      end

      def self.program?(rule)
        condition, = rule.pattern_conditions
        plan = rule.contextual_patterns&.first
        rule.patterns.one? && !rule.trailing && !rule.after_token && !rule.not_after_token && !condition.bol_only &&
          !condition.end_anchor && !!plan&.replay && plan.instructions.all? { |kind, *| OPCODES.include?(kind) }
      end
      private_class_method :program?

      def initialize(rules)
        @rules = rules
        @programs = rules.map { |rule| rule.contextual_patterns.first.instructions }
        classes = ByteClassSet.new
        @programs.each { |program| program.each { |kind, lo, hi| classes.add_range(lo, hi) if kind == :byte } }
        @ec, @class_count = classes.build
      end

      def build
        start = closure(@rules.each_with_index.map { |rule, index| [index, rule.contextual_patterns.first.entry] })
        return if start.last

        ids = { start => 0 }
        states = [start]
        bytes = Array.new(@class_count) { |class_id| @ec.index(class_id) }
        transitions = []
        while (threads, = states[transitions.length])
          return if states.length > STATE_LIMIT

          transitions << bytes.map do |byte|
            following = closure(targets(threads, byte))
            next if following == [[], nil]

            ids.fetch(following) do
              states << following
              ids[following] = states.length - 1
            end
          end
        end
        Minimizer.minimize(DFA.new(transitions: transitions, accepts: states.map { |_, label| [label].compact }, ec: @ec,
                                   class_count: @class_count, start: 0, rule_ids: @rules.map(&:index)))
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
        while (thread = pending.pop)
          program, address, idle_loops = thread
          next if !address || seen[thread]

          seen[thread] = true
          kind, first, second = @programs[program][address]
          case kind
          when :accept then return [active.uniq, @rules[program].pattern_conditions.first]
          when :byte then active << [program, address]
          when :choice then pending.push([program, second, idle_loops], [program, first, idle_loops])
          when :loop then pending.push([program, second, idle_loops], [program, first, [*idle_loops, address]])
          when :loop_end
            idle = idle_loops.include?(first)
            pending.push([program, idle ? second : first, idle_loops])
          end
        end
        [active.uniq, nil]
      end
    end
  end
end
