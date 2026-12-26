# frozen_string_literal: true

require_relative "regexp_source"

module Flexr
  module Export
    # Forbids the characters after a match where Flexr takes a longer match, as in `if(?![a-z])`. An ordered engine
    # would stop at the earlier, shorter rule. The exporter proves the result, so a guard may be a guess.
    # ranges: forbidden code points. folds: true when spellings with FOLDS have no guard, because /i adds them to a
    # keyword but not to the name rule that continues it.
    Guard = Data.define(:ranges, :folds) do
      def self.after(dfa, input, offset, length)
        start = dfa.start_at(input, offset, offset.zero? || input.getbyte(offset - 1) == 0x0a)
        state = input.byteslice(offset, length).each_byte.reduce(start) { |from, byte| from && dfa.transition(from, byte) }
        state ? RegexpSource.normalize(leads(dfa, state)) : []
      end

      def self.fold?(text) = text.dup.force_encoding(Encoding::UTF_8).each_char.any? { |character| RegexpSource.include?(Guard::FOLDS, character.ord) }

      def self.leads(dfa, state)
        memo = {}
        (0..0xf4).flat_map do |byte|
          next [] if byte.between?(0x80, 0xc1) || !(target = dfa.transition(state, byte))

          count = [0xc0, 0xe0, 0xf0].count { |lead| byte >= lead }
          base = count.zero? ? byte : (byte & (0x3f >> count)) << (6 * count)
          tails(dfa, target, count, memo).map { |lo, hi| [base + lo, base + hi] }
        end
      end

      # Accepted UTF-8 endings of `count` continuation bytes, as merged ranges.
      def self.tails(dfa, state, count, memo)
        return dfa.accepts.fetch(state).empty? ? [] : [[0, 0]] if count.zero?

        memo[[state, count]] ||= (0x80..0xbf).each_with_object([]) do |byte, ranges|
          next unless (target = dfa.transition(state, byte))

          base = (byte & 0x3f) << (6 * (count - 1))
          tails(dfa, target, count - 1, memo).each do |lo, hi|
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
        forbidden = "(?!#{writer.set(ranges)})"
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
    Guard::FOLDS = [[0x17f, 0x17f], [0x212a, 0x212a]].freeze
  end
end
