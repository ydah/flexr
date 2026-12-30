# frozen_string_literal: true

require_relative "regexp_source"

module Flexr
  module Export
    # Forbids the characters after a match where Flexr takes a longer match, as in `if(?![a-z])`. An ordered engine
    # would stop at the earlier, shorter rule. The exporter proves the result, so a guard may be a guess.
    # ranges: forbidden code points. folds: true when spellings with FOLDS have no guard, because /i adds them to a
    # keyword but not to the name rule that continues it. paths: forbidden sequences of characters, each a list of
    # ranges, where one character does not tell, as in `[0-9]+(?![0-9]|\.[0-9])` before `[0-9]+(\.[0-9]+)?`.
    Guard = Data.define(:ranges, :folds, :paths) do
      def initialize(folds: false, paths: [], **) = super

      # Returns the guard with one more reason to reject the match that `continuation` makes longer, or nil.
      def self.extend(guard, dfa, input, offset, length, continuation)
        guard ||= new(ranges: [])
        ranges = RegexpSource.normalize([*guard.ranges, *after(dfa, input, offset, length)])
        return guard.with(ranges: ranges) unless ranges == guard.ranges

        path = path(dfa, state_after(dfa, input, offset, length), continuation)
        guard.with(paths: [*guard.paths, path]) if path && !guard.paths.include?(path) && guard.paths.length < Guard::MAX_PATHS
      end

      # The shortest start of the continuation that already makes a longer match, with each character generalized to
      # the characters that reach the same state. A line-based editor cannot look past a line feed.
      def self.path(dfa, state, continuation)
        return unless state

        states = [state]
        continuation.dup.force_encoding(Encoding::UTF_8).each_char do |character|
          states << character.each_byte.reduce(states.last) { |from, byte| from && dfa.transition(from, byte) }
          break unless states.last && dfa.accepts.fetch(states.last).empty?
        end
        return unless states.last && states.length.between?(3, Guard::MAX_PATH_LENGTH + 1)

        path = states.each_cons(2).with_index(2).map do |(from, to), index|
          last = index == states.length
          RegexpSource.normalize(leads(dfa, from) { |reached| last ? !dfa.accepts.fetch(reached).empty? : reached == to })
        end
        path unless path.any? { |ranges| ranges.empty? || RegexpSource.include?(ranges, 0x0a) }
      end

      def self.state_after(dfa, input, offset, length)
        start = dfa.start_at(input, offset, offset.zero? || input.getbyte(offset - 1) == 0x0a)
        input.byteslice(offset, length).each_byte.reduce(start) { |from, byte| from && dfa.transition(from, byte) }
      end

      def self.after(dfa, input, offset, length)
        state = state_after(dfa, input, offset, length)
        state ? RegexpSource.normalize(leads(dfa, state) { |reached| !dfa.accepts.fetch(reached).empty? }) : []
      end

      def self.fold?(text) = text.dup.force_encoding(Encoding::UTF_8).each_char.any? { |character| RegexpSource.include?(Guard::FOLDS, character.ord) }

      def self.leads(dfa, state, &)
        memo = {}
        (0..0xf4).flat_map do |byte|
          next [] if byte.between?(0x80, 0xc1) || !(target = dfa.transition(state, byte))

          count = [0xc0, 0xe0, 0xf0].count { |lead| byte >= lead }
          base = count.zero? ? byte : (byte & (0x3f >> count)) << (6 * count)
          tails(dfa, target, count, memo, &).map { |lo, hi| [base + lo, base + hi] }
        end
      end

      # UTF-8 endings of `count` continuation bytes that reach a wanted state, as merged ranges.
      def self.tails(dfa, state, count, memo, &wanted)
        return wanted.call(state) ? [[0, 0]] : [] if count.zero?

        memo[[state, count]] ||= (0x80..0xbf).each_with_object([]) do |byte, ranges|
          next unless (target = dfa.transition(state, byte))

          base = (byte & 0x3f) << (6 * (count - 1))
          tails(dfa, target, count - 1, memo, &wanted).each do |lo, hi|
            if ranges.any? && ranges.last.last + 1 == base + lo
              ranges[-1] = [ranges.last.first, base + hi]
            else
              ranges << [base + lo, base + hi]
            end
          end
        end
      end
      private_class_method :leads, :tails

      def render(ast, writer)
        sequences = paths.map { |path| path.map { |set| writer.set(set) }.join }
        forbidden = "(?!#{[*(writer.set(ranges) unless ranges.empty?), *sequences].join('|')})"
        return "(?:#{writer.render(ast)})#{forbidden}" unless folds

        plain = without_folds(ast)
        ["(?:#{writer.render(plain)})#{forbidden}", writer.render(with_fold(ast))].join("|")
      end

      private

      def without_folds(node)
        case node
        when Regexp::AST::CharClass, Regexp::AST::CodepointRange
          Regexp::AST::CharClass.new(ranges: split(node).first, negated: false, loc: node.loc)
        when Regexp::AST::Seq, Regexp::AST::Alt then node.class.new(children: node.children.map { |child| without_folds(child) }, loc: node.loc)
        when Regexp::AST::Repeat then node.dup.tap { |copy| copy.child = without_folds(node.child) }
        when Regexp::AST::NamedCapture then without_folds(node.child)
        else node
        end
      end

      # Spellings with at least one character of FOLDS, or nil if there are none.
      def with_fold(node)
        case node
        when Regexp::AST::CharClass, Regexp::AST::CodepointRange
          folds = split(node).last
          Regexp::AST::CharClass.new(ranges: folds, negated: false, loc: node.loc) unless folds.empty?
        when Regexp::AST::Alt then alternatives(node, node.children.filter_map { |child| with_fold(child) })
        when Regexp::AST::Seq
          alternatives(node, node.children.each_with_index.filter_map do |child, index|
            next unless (folded = with_fold(child))

            Regexp::AST::Seq.new(children: [*node.children.first(index), folded, *node.children.drop(index + 1)], loc: node.loc)
          end)
        when Regexp::AST::NamedCapture then with_fold(node.child)
        when Regexp::AST::Repeat
          raise RegexpSource::Unrenderable, "a case-insensitive repetition" if with_fold(node.child)
        end
      end

      def alternatives(node, children)
        children.length > 1 ? Regexp::AST::Alt.new(children: children, loc: node.loc) : children.first
      end

      def split(node)
        ranges = RegexpSource.ranges(node)
        folds = Guard::FOLDS.select { |point, _| RegexpSource.include?(ranges, point) }
        [folds.empty? ? ranges : RegexpSource.complement([*RegexpSource.complement(ranges), *folds]), folds]
      end
    end
    # The characters outside ASCII that /i matches with one ASCII letter: long s and the Kelvin sign.
    Guard::MAX_PATHS = 8
    Guard::MAX_PATH_LENGTH = 4
    Guard::FOLDS = [[0x17f, 0x17f], [0x212a, 0x212a]].freeze
  end
end
