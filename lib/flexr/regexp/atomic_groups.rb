# frozen_string_literal: true

module Flexr
  module Regexp
    # A DFA follows every way to match a group, while Ruby keeps only the first match of an atomic
    # group. Both give the same tokens when that first match is also the longest one, and when the
    # rest of the pattern can read the text after a shorter match in another way after the longest one.
    class AtomicGroups
      LEAVES = [AST::CharClass, AST::CodepointRange, AST::ByteRange].freeze
      LINE_FEED = AST::CodepointRange.new(lo: 0x0a, hi: 0x0a).freeze
      # ponytail: one fixed budget for NFA states and for steps; patterns that need more count as unproven.
      LIMIT = 50_000

      # The NFA of a regexp, a lookahead, or an atomic group. It matches the atomic groups inside like
      # plain ones, and records the state after each outermost one.
      class Scope
        Leaf = Data.define(:node, :target)
        FINAL = 0
        private_constant :Leaf

        attr_reader :exits, :lookaheads, :choices

        def initialize(root, groups, lazy = {})
          @groups = groups
          @lazy = lazy
          @ordered = groups.key?(root)
          @states = [:final]
          @exits = []
          @lookaheads = []
          # Each lazy repeat, with the state that repeats it and the state after it.
          @choices = []
          @start = build_node(root, FINAL)
        end

        def start = closure([@start])

        # The states that +indexes+ lead to without reading a character, in Ruby's order of preference.
        def closure(indexes)
          seen = {}
          pending = indexes.reverse
          result = []
          while (index = pending.pop)
            next if seen[index]

            seen[index] = true
            state = @states[index]
            state.is_a?(Array) ? pending.concat(state.reverse) : result << index
          end
          result
        end

        def step(indexes, letter)
          closure(indexes.filter_map { |index| @states[index].target if leaf?(index) && letter.key?(@states[index].node) })
        end

        def letters(indexes, letters) = indexes.flat_map { |index| leaf?(index) ? letters.fetch(@states[index].node) : [] }.uniq

        def leaves = @states.grep(Leaf).map(&:node).uniq(&:object_id)

        def leaf?(index) = @states[index].is_a?(Leaf)

        def kind?(indexes, kind) = indexes.any? { |index| @states[index] == kind }

        private

        def build(node, target)
          return build_node(node, target) unless @groups.key?(node)

          @exits << [node, target]
          outermost = @exits.length
          build_node(node, target).tap { @exits.slice!(outermost..) }
        end

        def build_node(node, target)
          case node
          when *LEAVES then add(Leaf.new(node: node, target: target))
          when AST::Empty then target
          when AST::Seq then node.children.reverse.inject(target) { |following, child| build(child, following) }
          when AST::Alt then add(node.children.map { |child| build(child, target) })
          when AST::Repeat
            return repeat(node, target) if @groups.empty? || !@lazy.key?(node)

            add([build(node.child, add(:condition)), *(target if node.minimum.zero?)])
          when AST::NamedCapture then build(node.child, target)
          when AST::Anchor then add(%i[eol eof final_eol].include?(node.kind) ? :line_end : :condition)
          when AST::Lookahead
            # A lookahead only asks whether its child matches at all, so that it is a scope of its own.
            @lookaheads << node.child
            add(:condition)
          else
            build(node.child, add(:condition)) if node.respond_to?(:child)
            add(:condition)
          end
        end

        def repeat(node, target)
          following = target
          required = node.minimum
          if node.maximum
            (node.maximum - required).times { following = add([build(node.child, following), target]) }
          else
            following = add(nil)
            body = build(node.child, following)
            # Ruby stops repeating a child that matches the empty string. The order of attempts here has no such rule.
            @states[following] = @ordered && AST.nullable?(node.child) ? :condition : [body, target]
            @choices << [node, body, target] if @lazy.key?(node)
            return following if required.zero?

            following = body
            required -= 1
          end
          required.times { following = build(node.child, following) }
          following
        end

        def add(state)
          throw :unproven, @groups.keys.first if @states.length >= LIMIT
          @states << state
          @states.length - 1
        end
      end
      private_constant :LEAVES, :LINE_FEED, :LIMIT, :Scope

      # +groups+ and +lazy+ hold the atomic nodes and the lazy repeats of +root+ by identity. The block returns
      # the character ranges of a leaf.
      def initialize(root, groups, lazy = {}, &ranges)
        # The root is a scope of its own even if the whole regexp is one group.
        @root = AST::Seq.new(children: [root])
        @groups = groups
        @lazy = lazy
        @ranges = ranges
        @ends_pattern = false
        @steps = 0
      end

      # Returns the first group whose shorter matches could change the result, or nil.
      def unproven
        pending = [@root]
        checked = {}.compare_by_identity
        catch(:unproven) do
          while (node = pending.shift)
            next if checked[node]

            checked[node] = true
            scope = Scope.new(node, @groups, @lazy)
            @letters = letters(scope.leaves)
            throw :unproven, node if @groups.key?(node) && !first_longest?(scope)
            scope.exits.each do |group, target|
              throw :unproven, group unless absorbed?(Scope.new(group, @groups, @lazy), scope, scope.closure([target]), root: node.equal?(@root))
            end
            pending.concat(scope.exits.map(&:first), scope.lookaheads)
          end
        end
      end

      # Returns the lazy repeats that match like greedy ones, for a regexp without atomic groups. After each
      # repetition, the next character decides whether the repeat goes on. A lookahead only asks whether it matches.
      def greedy_repeats(lookaheads:)
        catch(:unproven) do
          scope = Scope.new(@root, @groups, @lazy)
          @letters = letters(scope.leaves)
          split = scope.choices.reject { |_, body, rest| exclusive?(scope, scope.closure([body]), scope.closure([rest])) }
          repeats = scope.choices.map(&:first) - split.map(&:first)
          lookaheads ? repeats + scope.lookaheads.flat_map { |node| lazy_repeats(node) } : repeats
        end || []
      end

      # Whether no match of the root is the start of another one.
      def prefix_free?
        scope = Scope.new(@root, @groups)
        @letters = letters(scope.leaves)
        walk([[scope.start]]) do |(states), pairs|
          return false if scope.kind?(states, :condition) || scope.kind?(states, :line_end)
          return false if states.include?(Scope::FINAL) && states.length > 1

          scope.letters(states, @letters).each { |letter| pairs << [step(scope, states, letter)] }
        end
        true
      end

      # Whether a group ends the regexp, so that only longest match drops its shorter matches.
      def ends_pattern? = @ends_pattern

      private

      def lazy_repeats(node)
        scope = Scope.new(node, @groups, @lazy)
        scope.choices.map(&:first) + scope.lookaheads.flat_map { |child| lazy_repeats(child) }
      end

      # Whether no character can both continue in the states of +body+ and in those of +rest+.
      def exclusive?(scope, body, rest)
        return false if [body, rest].any? { |states| states.include?(Scope::FINAL) || scope.kind?(states, :condition) }

        continued = scope.letters(body, @letters)
        return false if scope.kind?(body, :line_end)
        return false if scope.kind?(rest, :line_end) && continued.any? { |letter| letter.key?(LINE_FEED) }

        !continued.intersect?(scope.letters(rest, @letters))
      end

      # Whether the first match in Ruby's order is the longest one for every input.
      def first_longest?(scope)
        walk([[until_final(scope.start), scope.start]]) do |(kept, all), pairs|
          return false if scope.kind?(all, :condition) || scope.kind?(all, :line_end)
          return false if all.include?(Scope::FINAL) && !kept.include?(Scope::FINAL)

          scope.letters(all, @letters).each do |letter|
            pairs << [until_final(step(scope, kept, letter)), step(scope, all, letter)]
          end
        end
        true
      end

      # Ruby drops the ways that it would try after a match.
      def until_final(states) = states.take((states.index(Scope::FINAL) || states.length) + 1)

      # Whether +after+, the states of the scope after the group's longest match, can read whatever they read
      # after a shorter match.
      def absorbed?(group, scope, after, root:)
        matches = []
        walk([[group.start]]) do |(states), pairs|
          matches << [states - [Scope::FINAL], after] if states.include?(Scope::FINAL)
          group.letters(states, @letters).each { |letter| pairs << [step(group, states, letter)] }
        end
        walk(matches) do |(longer, rest), pairs|
          next if longer.empty? || rest.empty?
          return false if scope.kind?(rest, :condition)

          if rest.include?(Scope::FINAL)
            return false unless after.include?(Scope::FINAL)

            @ends_pattern ||= root
          end
          group.letters(longer, @letters).each do |letter|
            return false if letter.key?(LINE_FEED) && scope.kind?(rest, :line_end)

            following = step(group, longer, letter)
            remaining = step(scope, rest, letter)
            return false if following.include?(Scope::FINAL) && !included?(scope, remaining, after)

            pairs << [following - [Scope::FINAL], remaining]
          end
        end
        true
      end

      # Whether +others+ match every text that +states+ match.
      def included?(scope, states, others)
        walk([[states - others, others]]) do |(left, right), pairs|
          return false unless left.all? { |index| scope.leaf?(index) }

          scope.letters(left, @letters).each do |letter|
            reached = step(scope, right, letter)
            pairs << [step(scope, left, letter) - reached, reached]
          end
        end
        true
      end

      def walk(pending)
        seen = {}
        while (entry = pending.pop)
          next if seen[entry]

          seen[entry] = true
          yield entry, pending
        end
      end

      def step(scope, states, letter)
        throw :unproven, @groups.keys.first if (@steps += 1) > LIMIT
        scope.step(states, letter)
      end

      # Characters that belong to the same leaves are one letter. Returns the letters of each leaf, where a
      # letter is the set of its leaves.
      def letters(leaves)
        edges = Hash.new { |hash, key| hash[key] = [] }
        [LINE_FEED, *leaves].each do |leaf|
          ranges = leaf.equal?(LINE_FEED) ? [[0x0a, 0x0a]] : @ranges.call(leaf)
          ranges.each do |lo, hi|
            edges[lo] << [leaf, 1]
            edges[hi + 1] << [leaf, -1]
          end
        end
        open = Hash.new(0).compare_by_identity
        letters = edges.sort_by(&:first).map do |_, changes|
          changes.each { |leaf, change| open[leaf] += change }
          open.select { |_, count| count.positive? }
        end.uniq(&:keys)
        leaves.each_with_object({}.compare_by_identity) do |leaf, result|
          result[leaf] = letters.select { |letter| letter.key?(leaf) }
        end
      end
    end
  end
end
