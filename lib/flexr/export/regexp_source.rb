# frozen_string_literal: true

module Flexr
  module Export
    # Writes a parsed Flexr regexp in a syntax subset that Onigmo, Oniguruma, and ECMAScript (`u` flag) read
    # the same way. Character classes are written as explicit code point sets, so flags, `.`, and shorthand
    # classes keep Flexr's meaning in every engine. Only escapes differ between dialects.
    class RegexpSource
      class Unrenderable < StandardError; end

      MAX_CODEPOINT = 0x10ffff
      SURROGATES = (0xd800..0xdfff)
      ANY = [[0, SURROGATES.begin - 1], [SURROGATES.end + 1, MAX_CODEPOINT]].freeze
      WORD = /\A[A-Za-z0-9_]\z/
      SYNTAX = '^$\\.*+?()[]{}|'
      CLASS_SYNTAX = '\\]^-['
      # Monarch expands `@name` and `$Sn` in regexp source, and `&&` is class intersection in Onigmo.
      HEX_ESCAPED = { ecmascript: "$@&", onigmo: "&", oniguruma: "&" }.freeze
      private_constant :WORD, :SYNTAX, :CLASS_SYNTAX, :HEX_ESCAPED

      attr_reader :dialect

      def initialize(dialect)
        raise ArgumentError, "unknown regexp dialect #{dialect.inspect}" unless HEX_ESCAPED.key?(dialect)

        @dialect = dialect
      end

      def render(node)
        case node
        when Regexp::AST::Empty then ""
        when Regexp::AST::CodepointRange, Regexp::AST::CharClass then set(self.class.ranges(node))
        when Regexp::AST::Seq
          node.children.map { |child| child.is_a?(Regexp::AST::Alt) ? group(render(child)) : render(child) }.join
        when Regexp::AST::Alt then node.children.map { |child| render(child) }.join("|")
        when Regexp::AST::Repeat then "#{atom(node.child)}#{quantifier(node)}"
        when Regexp::AST::NamedCapture then group(render(node.child))
        when Regexp::AST::Lookahead then lookahead(node)
        when Regexp::AST::FirstEnding
          # `X*?T` reads X only where T does not start.
          repeat, *rest = node.child.children
          terminator = render(sequence(rest))
          "(?:(?!#{terminator})#{atom(repeat.child)})*#{terminator}"
        else raise Unrenderable, node.class.name.split("::").last
        end
      end

      # The parser's form of `X*?T` for a regexp that ends with `(?:(?!T)X)*T`.
      def first_ending(node)
        return node unless node.is_a?(Regexp::AST::Seq)

        node.children.each_with_index do |child, index|
          next unless child in Regexp::AST::Repeat[minimum: 0, maximum: nil, child: Regexp::AST::Seq[children: [Regexp::AST::Lookahead[negative: true] => ahead, *body]]]

          rest = node.children.drop(index + 1)
          next unless render(sequence([ahead.child])) == render(sequence(rest))

          tail = sequence([child.dup.tap { |copy| copy.child = body.one? ? body.first : sequence(body) }, *rest])
          return sequence([*node.children.first(index), Regexp::AST::FirstEnding.new(tail)])
        end
        node
      rescue Unrenderable
        node
      end

      def literal(text) = text.each_char.map { |character| character_source(character.ord, in_class: false) }.join

      def set(ranges)
        ranges = self.class.normalize(ranges)
        raise Unrenderable, "empty character set" if ranges.empty?
        return character_source(ranges.first.first, in_class: false) if ranges.one? && ranges.first.first == ranges.first.last

        complement = self.class.complement(ranges)
        if !complement.empty? && complement.length < ranges.length
          "[^#{complement.map { |range| class_range(range) }.join}]"
        else
          "[#{ranges.map { |range| class_range(range) }.join}]"
        end
      end

      def group(source) = "(?:#{source})"

      def lookahead(node) = "(?#{node.negative ? '!' : '='}#{render(node.child)})"

      # Splits the context after the match from a parsed regexp, as lookaheads. Leaves it in the regexp if there is no
      # lookahead with its meaning.
      def self.split_ahead(node)
        children = node.is_a?(Regexp::AST::Seq) ? node.children : [node]
        size = children.reverse.take_while { |child| right_context?(child) }.length
        return [node, []] if size.zero?

        rest = children[0...-size]
        body = rest.one? ? rest.first : Regexp::AST::Seq.new(children: rest, loc: node.loc)
        ahead = children.last(size).map { |child| ahead(child, body) }
        ahead.all? ? [body, ahead] : [node, []]
      end

      # The lookaheads in parsed regexps, also those inside other lookaheads.
      def self.lookaheads(*nodes)
        nodes.flat_map do |node|
          case node
          when Regexp::AST::Lookahead then [node, *lookaheads(node.child)]
          when Regexp::AST::Seq, Regexp::AST::Alt then lookaheads(*node.children)
          when Regexp::AST::Repeat, Regexp::AST::NamedCapture then lookaheads(node.child)
          else []
          end
        end
      end

      # The regexp with each `$` and `\z` as a lookahead, which can stand in any place.
      def self.end_lookaheads(node)
        case node
        when Regexp::AST::Anchor
          return node unless %i[eol line_end eof].include?(node.kind)

          Regexp::AST::Lookahead.new(child: character(node.kind == :eof ? ANY : complement([[0x0a, 0x0a]])), negative: true)
        when Regexp::AST::Seq, Regexp::AST::Alt
          node.class.new(children: node.children.map { |child| end_lookaheads(child) }, loc: node.loc)
        when Regexp::AST::Repeat, Regexp::AST::NamedCapture, Regexp::AST::Lookahead
          node.dup.tap { |copy| copy.child = end_lookaheads(node.child) }
        else node
        end
      end

      def self.right_context?(node) = node.is_a?(Regexp::AST::Lookahead) || node.is_a?(Regexp::AST::WordBoundary)

      def self.ahead(node, body)
        case node
        when Regexp::AST::Lookahead then node
        when Regexp::AST::WordBoundary
          word = Unicode::Property.boundary_word_ranges(binary: node.binary)
          last = last_characters(body)
          return unless last

          inside = normalize(word + last) == normalize(word)
          Regexp::AST::Lookahead.new(child: character(word), negative: inside ^ node.negative) if inside || normalize(complement(word) + last) == complement(word)
        end
      end

      def self.character(ranges) = Regexp::AST::CharClass.new(ranges: ranges, negated: false)

      # The characters that can end a match, or nil if the match can be empty or its end is unknown.
      def self.last_characters(node)
        case node
        when Regexp::AST::CodepointRange, Regexp::AST::CharClass then ranges(node)
        when Regexp::AST::Alt then node.children.map { |child| last_characters(child) || (return nil) }.flatten(1)
        when Regexp::AST::NamedCapture then last_characters(node.child)
        when Regexp::AST::Repeat then last_characters(node.child) if node.minimum.positive?
        when Regexp::AST::Seq
          index = node.children.rindex { |child| !Regexp::AST.nullable?(child) } or return
          node.children.drop(index).flat_map do |child|
            last_characters(child.is_a?(Regexp::AST::Repeat) ? child.child : child) || (return nil)
          end
        end
      end
      private_class_method :right_context?, :ahead, :character, :last_characters

      def self.ranges(node)
        case node
        when Regexp::AST::CodepointRange then normalize([[node.lo, node.hi]])
        when Regexp::AST::CharClass
          ranges = normalize(node.ranges.flat_map { |range| range.first == Regexp::AST::Property ? property(*range.drop(1)) : [range] })
          node.negated ? complement(ranges) : ranges
        end
      end

      # Written as code points because each engine has its own Unicode tables.
      def self.property(negated, name, fold)
        ranges = Unicode::Property.ranges(name)
        ranges = Unicode::CaseFold.fold(ranges) if fold
        negated ? complement(ranges) : ranges
      end

      def self.normalize(ranges)
        sorted = ranges.flat_map do |lo, hi|
          [[lo, [hi, SURROGATES.begin - 1].min], [[lo, SURROGATES.end + 1].max, hi]].select { |first, last| first <= last }
        end.sort
        sorted.each_with_object([]) do |(lo, hi), merged|
          if merged.any? && lo <= merged.last.last + 1
            merged.last[1] = [merged.last.last, hi].max
          else
            merged << [lo, hi]
          end
        end
      end

      def self.complement(ranges)
        result = []
        start = 0
        normalize(ranges).each do |lo, hi|
          result << [start, lo - 1] if start < lo
          start = hi + 1
        end
        result << [start, MAX_CODEPOINT] if start <= MAX_CODEPOINT
        normalize(result)
      end

      # The regexp with the longest choices of each alternation first. Flexr matches the same text in any order.
      def self.longest_first(node)
        case node
        when Regexp::AST::Alt
          children = node.children.map { |child| longest_first(child) }
          node.class.new(children: children.sort_by.with_index { |child, index| [*lengths(child).reverse.map(&:-@), index] }, loc: node.loc)
        when Regexp::AST::Seq then node.class.new(children: node.children.map { |child| longest_first(child) }, loc: node.loc)
        when Regexp::AST::Repeat, Regexp::AST::NamedCapture then node.dup.tap { |copy| copy.child = longest_first(node.child) }
        else node
        end
      end

      # The regexps for the choices of the first alternation, which can stand between other parts. Together they match the
      # same text, but an ordered engine can prefer another match after an optional part. The exporter proves the order.
      def self.choices(node)
        case node
        when Regexp::AST::Alt then node.children
        when Regexp::AST::NamedCapture then choices(node.child)
        when Regexp::AST::Seq
          index = node.children.index { |child| choices(child).length > 1 }
          return [node] unless index

          choices(node.children.fetch(index)).map do |choice|
            Regexp::AST::Seq.new(children: [*node.children.first(index), choice, *node.children.drop(index + 1)], loc: node.loc)
          end
        else [node]
        end
      end

      # The shortest and longest match in characters.
      def self.lengths(node)
        case node
        when Regexp::AST::Empty, Regexp::AST::Lookahead then [0, 0]
        when Regexp::AST::CodepointRange, Regexp::AST::CharClass then [1, 1]
        when Regexp::AST::Seq then node.children.map { |child| lengths(child) }.transpose.map(&:sum)
        when Regexp::AST::Alt then node.children.map { |child| lengths(child) }.transpose.then { |least, most| [least.min, most.max] }
        when Regexp::AST::NamedCapture then lengths(node.child)
        when Regexp::AST::Repeat
          least, most = lengths(node.child)
          [least * node.minimum, node.maximum&.zero? || most.zero? ? 0 : most * (node.maximum || Float::INFINITY)]
        else [0, Float::INFINITY]
        end
      end
      private_class_method :lengths

      # The text of a regexp without choices, or nil. Spellings that differ only in case count as one text.
      def self.word(node)
        case node
        when Regexp::AST::CodepointRange, Regexp::AST::CharClass
          points = ranges(node)
          return if points.sum { |lo, hi| hi - lo + 1 } > 4

          spellings = points.flat_map { |lo, hi| [*lo..hi].pack("U*").downcase(:fold).chars }.uniq
          spellings.first if spellings.one?
        when Regexp::AST::Seq
          words = node.children.map { |child| word(child) }
          words.join if words.any? && words.all?
        end
      end

      def self.include?(ranges, codepoint) = ranges.any? { |lo, hi| codepoint.between?(lo, hi) }

      private

      def sequence(children) = Regexp::AST::Seq.new(children: children)

      def atom(node)
        single = node.is_a?(Regexp::AST::CharClass) || node.is_a?(Regexp::AST::CodepointRange)
        single ? render(node) : group(render(node))
      end

      def quantifier(node)
        minimum = node.minimum
        maximum = node.maximum
        return "*" if minimum.zero? && maximum.nil?
        return "+" if minimum == 1 && maximum.nil?
        return "?" if minimum.zero? && maximum == 1
        return "{#{minimum}}" if minimum == maximum

        "{#{minimum},#{maximum}}"
      end

      def class_range((lo, hi))
        first = character_source(lo, in_class: true)
        return first if lo == hi
        return first + character_source(hi, in_class: true) if hi == lo + 1

        "#{first}-#{character_source(hi, in_class: true)}"
      end

      def character_source(codepoint, in_class:)
        character = codepoint.chr(Encoding::UTF_8)
        return character if WORD.match?(character)
        return hex(codepoint) if HEX_ESCAPED.fetch(@dialect).include?(character)
        return "\\#{character}" if (in_class ? CLASS_SYNTAX : SYNTAX).include?(character)
        return character if codepoint.between?(0x20, 0x7e)

        hex(codepoint)
      end

      def hex(codepoint)
        digits = codepoint.to_s(16).upcase
        case @dialect
        when :oniguruma then "\\x{#{digits}}"
        when :ecmascript then codepoint <= 0xff ? format("\\x%02X", codepoint) : "\\u{#{digits}}"
        else "\\u{#{digits}}"
        end
      end
    end
  end
end
