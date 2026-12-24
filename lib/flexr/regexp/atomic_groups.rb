# frozen_string_literal: true

module Flexr
  module Regexp
    # A DFA follows every way to match a group, while Ruby keeps only the first match of an atomic
    # group. Both give the same tokens when that first match is also the longest one and no
    # character that could extend a shorter match can start the text after the group.
    class AtomicGroups
      LEAVES = [AST::CharClass, AST::CodepointRange, AST::ByteRange].freeze
      LINE_FEED = AST::CodepointRange.new(lo: 0x0a, hi: 0x0a).freeze
      private_constant :LEAVES, :LINE_FEED

      # +groups+ holds the atomic nodes of +root+ by identity. The block returns the character ranges of a leaf.
      def initialize(root, groups, &ranges)
        @root = root
        @groups = groups
        @ranges = Hash.new { |cache, leaf| cache[leaf] = ranges.call(leaf) }.compare_by_identity
        @absorbing = {}.compare_by_identity
        @ends_pattern = false
      end

      # Returns the first group whose shorter matches could change the result, or nil.
      def unproven
        catch(:unproven) do
          visit(@root, [:ending])
          nil
        end
      end

      # Whether a group ends the regexp, so that only longest match drops its shorter matches.
      def ends_pattern? = @ends_pattern

      private

      def visit(node, follow)
        check(node, follow) if @groups.key?(node)
        case node
        when AST::Seq then each_with_follow(node, follow) { |child, after| visit(child, after) }
        when AST::Alt then node.children.each { |child| visit(child, follow) }
        when AST::Repeat then visit(node.child, repeat_follow(node, follow))
        when AST::NamedCapture then visit(node.child, follow)
        # A positive or negative lookahead only asks whether its child matches at all.
        when AST::Lookahead then visit(node.child, [])
        when AST::Lookbehind, AST::Absence, Parser::LazyRepeat then visit(node.child, [:unknown])
        end
      end

      def check(node, follow)
        throw :unproven, node unless longest?(node, [])
        extensions = extensions(node)
        return if extensions.empty?

        throw :unproven, node unless disjoint?(extensions, follow)
        @ends_pattern = true if follow.include?(:ending)
      end

      # Whether Ruby's first match of the node is its longest match, because each character allows one choice.
      def longest?(node, follow)
        case node
        when *LEAVES, AST::Empty then true
        when AST::Seq then each_with_follow(node, follow) { |child, after| return false unless longest?(child, after) }
        when AST::Alt
          node.children.combination(2).all? { |pair| pair.all? { |child| leaf?(child) } || disjoint?(*pair.map { |child| first(child) }) } &&
            node.children[...-1].none? { |child| empty?(child) } && (!empty?(node) || disjoint?(first(node), follow)) &&
            node.children.all? { |child| longest?(child, follow) }
        when AST::Repeat
          !empty?(node.child) && longest?(node.child, repeat_follow(node, follow)) &&
            (node.minimum == node.maximum || disjoint?(first(node.child), follow))
        when AST::NamedCapture then longest?(node.child, follow)
        else false
        end
      end

      def each_with_follow(node, follow)
        node.children.reverse_each do |child|
          yield child, follow
          follow = first(child) + (empty?(child) ? follow : [])
        end
      end

      # In (?:X+|Y)*, a run of X that ends early continues at the same X, so that both ways match the same
      # text. Counted repeats tell the ways apart, so their next round starts at a copy of X.
      def repeat_follow(node, follow)
        return follow if node.maximum == 1

        unlimited = node.maximum.nil? && node.minimum <= 1
        @absorbing[node.child] = true if unlimited && leaf?(node.child)
        first(node.child).map { |leaf| unlimited || leaf.is_a?(Symbol) ? leaf : leaf.dup } + follow
      end

      # The leaves that can start the node's text. :unknown stands for conditions.
      def first(node)
        case node
        when *LEAVES then [node]
        when AST::Empty then []
        when AST::Seq
          node.children.each_with_object([]) do |child, result|
            result.concat(first(child))
            break result unless empty?(child)
          end
        when AST::Alt then node.children.flat_map { |child| first(child) }
        when AST::Repeat, AST::NamedCapture, Parser::LazyRepeat then first(node.child)
        when AST::Anchor then %i[eol eof final_eol].include?(node.kind) ? [LINE_FEED] : [:unknown]
        else [:unknown]
        end
      end

      # The leaves that can extend a match of the node to a longer one.
      def extensions(node)
        case node
        when AST::Seq
          node.children.reverse_each.with_object([]) do |child, result|
            result.concat(extensions(child))
            break result unless empty?(child)
          end
        when AST::Alt then node.children.flat_map { |child| extensions(child) } + (empty?(node) ? first(node) : [])
        when AST::Repeat then extensions(node.child) + (node.minimum == node.maximum ? [] : first(node.child))
        when AST::NamedCapture then extensions(node.child)
        else []
        end
      end

      def empty?(node)
        case node
        when AST::Empty then true
        when AST::Seq then node.children.all? { |child| empty?(child) }
        when AST::Alt then node.children.any? { |child| empty?(child) }
        when AST::Repeat, Parser::LazyRepeat then node.minimum.zero? || empty?(node.child)
        when AST::NamedCapture then empty?(node.child)
        else false
        end
      end

      def leaf?(node) = LEAVES.include?(node.class)

      def disjoint?(leaves, others)
        leaves.none? { |leaf| others.any? { |other| conflict?(leaf, other) } }
      end

      def conflict?(leaf, other)
        return false if other == :ending
        return true if leaf == :unknown || other == :unknown
        return false if leaf.equal?(other) && @absorbing.key?(leaf)

        @ranges[leaf].any? { |lo, hi| @ranges[other].any? { |first, last| lo <= last && first <= hi } }
      end
    end
  end
end
