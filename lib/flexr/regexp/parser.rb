# frozen_string_literal: true

module Flexr
  module Regexp
    class Parser
      ESCAPES = {
        "n" => 0x0a, "t" => 0x09, "r" => 0x0d, "f" => 0x0c,
        "v" => 0x0b, "a" => 0x07, "e" => 0x1b
      }.freeze
      PROPERTY_ALIASES = {
        "digit" => "Nd", "alpha" => "Alphabetic", "alnum" => "Alnum",
        "word" => "Word", "space" => "Space"
      }.freeze
      POSIX_CLASSES = %w[alnum alpha blank cntrl digit graph lower print punct space upper word xdigit].freeze
      INTERVAL = /\G\{(?:[0-9]+(?:,[0-9]*)?|,[0-9]+)\}/
      MAX_BACKREFERENCE = 1000
      MAX_REFERENCE_EXPANSION = 256
      DEFAULT_REFERENCE_STRINGS = 16
      MAX_REFERENCE_BYTES = 64
      MAX_REFERENCE_WORK = 16_384
      Group = Struct.new(:name, :node, :loc, keyword_init: true)
      Reference = Struct.new(:target, :preceding, :ignorecase, :feature, :loc, keyword_init: true)
      private_constant :Group, :Reference
      LAZY_HELP = "for terminators of different lengths, rewrite rule(/x.*?(?:end|n)/) as " \
                  "rule(/x(?:(?!end|n).)*(?:end|n)/); keep the action; *? and +? are supported when the next " \
                  "character ends the repeat, or when only terminators of one length follow"
      ATOMIC_HELP = "flexr accepts (?>X), X*+, X++, and X?+ when X stops at a character that cannot follow it, " \
                    'as in rule(/"(?>[^"\\n]*)"/); if X may also stop earlier, use (?:X); keep the action'

      attr_reader :source

      def initialize(source, options: 0, encoding: Encoding::UTF_8, unicode: false, preserve_captures: false,
                     capture_offsets: nil, max_backreference_expansion: nil)
        @source = source
        @reference_limit = max_backreference_expansion || DEFAULT_REFERENCE_STRINGS
        @options = options
        @initial_options = options
        @encoding = encoding
        @unicode = unicode
        @capture_offsets = capture_offsets
        @preserve_captures = preserve_captures
        @index = 0
        @class_depth = 0
        @capture_count = 0
        @groups = []
        @references = []
        @named_capture = false
        @literals = {}.compare_by_identity
        @folded = {}.compare_by_identity
        @lazy_repeats = {}.compare_by_identity
        @atomic_groups = {}.compare_by_identity
        offset = 0
        @byte_offsets = [0]
        source.each_char do |character|
          offset += character.bytesize
          @byte_offsets << offset
        end
      end

      def parse
        node = parse_expression
        raise_syntax("unexpected `#{current}`") unless eof?
        settle_lazy_repeats(node) unless @lazy_repeats.empty?
        verify_atomic_groups(node) unless @atomic_groups.empty?
        node = lower_lazy_repeats(node) unless @lazy_repeats.empty?
        node = expand_references(node) unless @references.empty?
        validate_anchor_positions(node)
        node
      end

      # Whether the text of an atomic group at the end depends on longest match.
      def longest_only? = @longest_only

      # Whether Ruby's /i can match one character as several: nil if it cannot, :input if only one of the characters
      # in CaseFold::FULL in the input can match several characters of the regexp, or :pattern.
      def multiple_folds(node)
        return if @folded.empty? || @encoding == Encoding::BINARY
        return :pattern if @folded.each_key.any? { |item| Unicode::CaseFold::FULL.any? { |point, _| covers?(item, point) } }

        catch(:unknown) do
          _, _, pairs = neighbors(node)
          return pairs.any? { |pair| pair.all? { |item| @folded.key?(item) } && multiple_fold(pair) } ? :input : nil
        end
        :pattern
      end

      private

      # Standalone lexers embed only the parser, for regexps that the generator has verified.
      def verify_atomic_groups(node)
        return unless defined?(AtomicGroups)

        groups = AtomicGroups.new(node, @atomic_groups, @lazy_repeats) { |leaf| leaf_ranges(leaf) }
        unproven = groups.unproven
        raise unsupported("#{@atomic_groups.fetch(unproven)} that may not match like a plain group", ATOMIC_HELP) if unproven

        @longest_only = groups.ends_pattern?
      end

      # Keeps only the lazy repeats that can stop before a greedy one.
      def settle_lazy_repeats(node)
        return @lazy_repeats.clear unless defined?(AtomicGroups)
        return unless @atomic_groups.empty?

        # Under /i, this shape has a check for characters that Ruby matches as several.
        parts = lazy_parts(node)
        return if !@folded.empty? && @encoding != Encoding::BINARY && parts && one_character?(*parts)

        proof = AtomicGroups.new(node, @atomic_groups, @lazy_repeats) { |leaf| first_ranges(leaf) }
        proof.greedy_repeats(lookaheads: @references.empty? && !@named_capture).each { |repeat| @lazy_repeats.delete(repeat) }
      end

      def leaf_ranges(leaf)
        leaf.is_a?(AST::CharClass) ? materialize_class_ranges(leaf.ranges, negated: leaf.negated) : [[leaf.lo, leaf.hi]]
      end

      # The characters that Ruby can read first for a leaf: a UTF-8 byte is part of any character, and /i lets one
      # character match several.
      def first_ranges(leaf)
        ranges = leaf_ranges(leaf)
        return ranges if @encoding == Encoding::BINARY
        return [[0x80, 0x10ffff]] if leaf.is_a?(AST::ByteRange) && leaf.hi >= 0x80
        return ranges unless @folded.key?(leaf)

        ranges + Unicode::CaseFold::FULL.flat_map do |point, target|
          next [] unless [point, target.first].any? { |character| ranges.any? { |lo, hi| character.between?(lo, hi) } }

          [[point, point], *fold_ranges([[target.first, target.first]])]
        end
      end

      def possessive(node)
        return node unless consume?("+")

        @atomic_groups[node] = "possessive quantifier"
        node
      end

      def parse_expression
        starting = @index
        branches = [parse_sequence]
        branches << parse_sequence while consume?("|")
        return branches.first if branches.length == 1

        AST::Alt.new(children: branches, loc: span(starting))
      end

      def parse_sequence
        starting = @index
        children = []
        children << parse_quantified until [nil, ")", "|"].include?(current)
        return AST::Empty.new(loc: span(starting)) if children.empty?
        return children.first if children.length == 1

        AST::Seq.new(children: children, loc: span(starting))
      end

      def parse_quantified
        starting = @index
        node = parse_atom
        # A quantifier after another one repeats the repetition.
        until (repeated = parse_quantifier(node, starting)).equal?(node)
          node = repeated
        end
        node
      end

      def parse_quantifier(atom, starting)
        return atom unless ["*", "+", "?", "{"].include?(current)

        if consume?("*")
          return lazy_repeat(atom, 0, starting) if consume?("?")

          node = possessive(AST::Repeat.new(child: atom, minimum: 0, maximum: nil, loc: span(starting)))
          reject_postfix_quantifier
          return node
        end
        if consume?("+")
          return lazy_repeat(atom, 1, starting) if consume?("?")

          node = possessive(AST::Repeat.new(child: atom, minimum: 1, maximum: nil, loc: span(starting)))
          reject_postfix_quantifier
          return node
        end
        if consume?("?")
          node = possessive(AST::Repeat.new(child: atom, minimum: 0, maximum: 1, loc: span(starting)))
          reject_postfix_quantifier
          return node
        end

        return atom unless INTERVAL.match?(@source, @index)

        parse_repetition(atom, starting)
      end

      def parse_repetition(atom, starting)
        consume?("{")
        min = read_number
        range = current == ","
        max = if consume?(",")
          read_number unless current == "}"
        else
          min
        end
        expect("}")
        min ||= 0
        raise_syntax("invalid repetition") if max && max < min
        if (max || min) > 1000
          raise_diagnostic(
            diagnostic("FLEXR-E007", "repetition limit exceeds 1000",
                       help: "split the rule or use a smaller bounded repetition")
          )
        end
        # Ruby reads x{2}? as (?:x{2})? and x{2,3}+ as (?:x{2,3})+, but x{2,3}? as lazy.
        reject_postfix_quantifier if range && current == "?"

        AST::Repeat.new(child: atom, minimum: min, maximum: max, loc: span(starting))
      end

      def parse_atom
        starting = @index
        @escaped_value = false
        @escaped_byte = false
        @last_ranges = nil
        @reference = nil
        return parse_group if consume?("(")
        return parse_class if consume?("[")
        return parse_anchor if ["^", "$"].include?(current)

        if consume?(".")
          upper = @options.nobits?(::Regexp::MULTILINE) ? 0x0a - 1 : 0x10ffff
          return AST::CharClass.new(
            ranges: [[0, upper], [0x0b, 0x10ffff]], negated: false, loc: span(starting)
          )
        end

        if consume?("\\")
          # An escaped space or # is a character in extended mode too.
          case @source[@index]
          when "b", "B"
            return AST::WordBoundary.new(negative: advance == "B", binary: @encoding == Encoding::BINARY, loc: span(starting))
          when "R"
            advance
            return parse_linebreak(starting)
          when "X"
            advance
            return AST::Grapheme.new(binary: @encoding == Encoding::BINARY, loc: span(starting))
          when "A"
            advance
            return AST::Anchor.new(kind: :source_start, loc: span(starting))
          when "z", "Z"
            kind = advance == "z" ? :eof : :final_eol
            return AST::Anchor.new(kind: kind, loc: span(starting))
          end

          parse_escape
          return @reference.tap { |reference| reference.loc = span(starting) } if @reference
          if @last_ranges
            node = AST::CharClass.new(ranges: @last_ranges, negated: false, loc: span(starting))
            @folded[node] = true if ignorecase? && %w[p P].include?(@source[starting + 1])
            return node
          end
          return literal(AST::ByteRange.new(lo: @last_byte, hi: @last_byte, loc: span(starting))) if @escaped_byte
          return codepoint_node(read_codepoint, span(starting)) if @escaped_value
        end

        char = advance
        raise_syntax("unexpected end of expression") unless char
        codepoint_node(literal_codepoint(char), span(starting))
      end

      def parse_group
        starting = @index - 1
        saved_options = @options
        groups = @groups.length
        if consume?("?")
          prefix = parse_group_prefix
          if prefix == :global
            # Ruby reads a(?i)b|c as a(?i:b|c), up to the end of the enclosing group.
            node = parse_expression
            @options = saved_options
            return node
          end
        else
          @capture_count += 1
          @capture_offsets&.push(@byte_offsets.fetch(starting))
          @groups << Group.new
        end
        group = @groups[groups] if @groups.length > groups
        node = parse_expression
        expect(")")
        @options = saved_options if prefix
        return AST::Absence.new(child: node, loc: span(starting)) if prefix == :absence
        return AST::Lookahead.new(child: node, negative: prefix == :negative_lookahead, loc: span(starting)) if
          %i[positive_lookahead negative_lookahead].include?(prefix)
        return AST::Lookbehind.new(child: node, negative: prefix == :negative_lookbehind, loc: span(starting)) if
          %i[positive_lookbehind negative_lookbehind].include?(prefix)

        @atomic_groups[node] = "atomic group" if prefix == :atomic
        node = AST::NamedCapture.new(opening: prefix, child: node) if prefix.is_a?(String)
        if group
          group.node = node
          group.loc = span(starting)
        end
        node
      end

      def parse_group_prefix
        return true if consume?(":")
        if peek_prefix?("-mix:")
          @index += 5
          @options &= ~(::Regexp::IGNORECASE | ::Regexp::MULTILINE | ::Regexp::EXTENDED)
          return true
        end
        if ["i", "m", "x", "-"].include?(current)
          add = true
          flags = []
          while ["i", "m", "x", "-"].include?(current)
            if consume?("-")
              add = false
            else
              flags << [advance, add]
            end
          end
          if consume?(":")
            flags.each { |flag, enabled| update_option(flag, enabled) }
            return true
          end
          if consume?(")")
            flags.each { |flag, enabled| update_option(flag, enabled) }
            return :global
          end
          raise_syntax("invalid inline option group")
        end
        return :positive_lookahead if consume?("=")
        return :negative_lookahead if consume?("!")
        return :positive_lookbehind if consume?("<=")
        return :negative_lookbehind if consume?("<!")
        return :atomic if consume?(">")
        return named_capture_prefix("<", ">") if consume?("<")
        return named_capture_prefix("'", "'") if consume?("'")
        if peek_prefix?("(")
          raise unsupported("conditional groups",
                            "for this optional-prefix conditional, rewrite rule(/(a)?(?(1)b|c)/) as rule(/(?:ab|c)/); keep the action; other conditions need separate rules or state checks")
        end
        if consume?("~")
          raise unsupported("extended absence operators", "use an absence group (?~X) to exclude a subexpression") if peek_prefix?("|")

          return :absence
        end
        raise unsupported("unsupported group syntax", "use a non-capturing group (?:...)")
      end

      def named_capture_prefix(opener, closer)
        name = read_until(closer)
        @capture_count += 1
        @groups << Group.new(name: name)
        @named_capture = true
        @preserve_captures ? "#{opener}#{name}#{closer}" : true
      end

      def update_option(flag, enabled)
        bit = { "i" => ::Regexp::IGNORECASE, "m" => ::Regexp::MULTILINE, "x" => ::Regexp::EXTENDED }.fetch(flag)
        @options = enabled ? (@options | bit) : (@options & ~bit)
      end

      def codepoint_node(codepoint, location)
        return literal(AST::CodepointRange.new(lo: codepoint, hi: codepoint, loc: location)) if
          @options.nobits?(::Regexp::IGNORECASE)

        node = literal(AST::CharClass.new(ranges: fold_ranges([[codepoint, codepoint]]), negated: false, loc: location))
        @folded[node] = true
        node
      end

      def literal(node)
        @literals[node] = true
        node
      end

      def fold_ranges(ranges)
        folded = ranges.flat_map do |range|
          next [range] if range.first.is_a?(Module)
          next fold_binary_range(range) if @encoding == Encoding::BINARY

          lo, hi = range
          next Unicode::CaseFold.ranges(lo, hi) unless lo == hi && lo < 0x80

          (@ascii_case_folds ||= [])[lo] ||= Unicode::CaseFold.ranges(lo, hi)
        end
        merge_ranges(folded)
      end

      def fold_binary_range(range)
        alternatives = [[65, 90, 32], [97, 122, -32]].filter_map do |first, last, offset|
          lo = [range.first, first].max
          hi = [range.last, last].min
          [lo + offset, hi + offset] if lo <= hi
        end
        [range, *alternatives]
      end

      def parse_class
        starting = @index - 1
        @class_depth += 1
        negated = consume?("^")
        ranges = parse_class_set
        expect("]")
        ranges = merge_ranges(ranges)
        # Ruby folds the outermost class, after its set operations.
        ranges = fold_class(ranges, starting) if ignorecase? && @class_depth == 1
        node = AST::CharClass.new(ranges: ranges, negated: negated, loc: span(starting))
        @folded[node] = true if ignorecase? && !negated
        node
      ensure
        @class_depth -= 1
      end

      def parse_class_set
        ranges = parse_class_union
        while peek_prefix?("&&")
          @index += 2
          left = materialize_class_ranges(ranges, negated: false)
          ranges = intersect_ranges(left, materialize_class_ranges(parse_class_union, negated: false))
        end
        ranges
      end

      # Members that come only from \w or \W do not fold between ASCII and other characters.
      def fold_class(ranges, starting)
        return fold_ranges(ranges) if @unicode || @encoding == Encoding::BINARY ||
          !@source[starting...@index].match?(/\\w/i)

        finish = @index
        @index = starting + 1
        consume?("^")
        @without_word = true
        crossing = parse_class_set
        @index = finish
        properties, concrete = ranges.partition { |range| range.first.is_a?(Module) }
        within = [[[0, 0x7f]], [[0x80, 0x10ffff]]].flat_map do |side|
          intersect_ranges(merge_ranges(fold_ranges(intersect_ranges(concrete, side))), side)
        end
        crossing = intersect_ranges(concrete, materialize_class_ranges(crossing, negated: false))
        merge_ranges(properties + within + fold_ranges(crossing))
      ensure
        @without_word = false
      end

      def parse_class_union
        ranges = []
        # Ruby reads ] as a literal when it comes first.
        literal_bracket = @index if ["[", "^"].include?(@source[@index - 1])
        until eof? || (current == "]" && @index != literal_bracket) || peek_prefix?("&&")
          if current == "[" && @source[@index, 2] == "[:"
            ranges.concat(parse_posix_class)
            next
          elsif consume?("[")
            opening = @index
            nested = parse_class
            next if @without_word && nested.negated && @source[opening...@index].match?(/\\w/i)

            ranges.concat(nested.negated ? materialize_class_ranges(nested.ranges, negated: true) : nested.ranges)
            next
          end
          first = parse_class_atom
          if consume?("-")
            raise_syntax("a character class range cannot end in a nested class") if current == "["
            if current == "]" || peek_prefix?("&&")
              ranges.concat(first)
              ranges << [45, 45]
            else
              last = parse_class_atom
              ranges.concat(expand_class_range(first, last))
            end
          else
            ranges.concat(first)
          end
        end
        ranges
      end

      def parse_posix_class
        expect("[:")
        raw_name = read_until(":]")
        inner_negated = raw_name.start_with?("^")
        name = raw_name.delete_prefix("^")
        if @encoding != Encoding::BINARY && POSIX_CLASSES.include?(name)
          return [[AST::Property, false, "POSIX_^#{name}", true]] if inner_negated && ignorecase?

          return [[AST::Property, inner_negated, "POSIX_#{name}", ignorecase?]]
        end

        ranges = case name
        when "alnum" then [[48, 57], [65, 90], [97, 122]]
        when "alpha" then [[65, 90], [97, 122]]
        when "blank" then [[9, 9], [32, 32]]
        when "cntrl" then [[0, 31], [127, 127]]
        when "digit" then [[48, 57]]
        when "graph" then [[33, 126]]
        when "lower" then [[97, 122]]
        when "print" then [[32, 126]]
        when "punct" then [[33, 47], [58, 64], [91, 96], [123, 126]]
        when "space" then [[9, 13], [32, 32]]
        when "upper" then [[65, 90]]
        when "word" then Unicode::Property::ASCII_WORD
        when "xdigit" then [[48, 57], [65, 70], [97, 102]]
        else
          raise_syntax("unknown POSIX character class: #{name}")
        end
        inner_negated ? complement_ranges(ranges) : ranges
      end

      def parse_class_atom
        if consume?("\\")
          parse_escape
          return [[@last_byte, @last_byte]] if @escaped_byte
          return [[@last_codepoint, @last_codepoint]] if @escaped_value
          return @last_ranges
        end
        char = advance
        raise_syntax("unterminated character class") unless char
        codepoint = literal_codepoint(char)
        [[codepoint, codepoint]]
      end

      def expand_class_range(first, last)
        raise_syntax("character class range endpoints must be single characters") if
          [first, last].any? { |atom| atom.length != 1 || atom.first.first.is_a?(Module) }
        lo = first.first.first
        hi = last.first.first
        raise_syntax("invalid character class range") if lo > hi
        [[lo, hi]]
      end

      def materialize_class_ranges(ranges, negated:)
        concrete = ranges.flat_map do |range|
          if range.first == AST::Property
            property = Unicode::Property.ranges(range[2])
            range[1] ? complement_ranges(property) : property
          else
            [range]
          end
        end
        concrete = merge_ranges(concrete)
        negated ? complement_ranges(concrete) : concrete
      end

      def intersect_ranges(left, right)
        result = []
        left_index = 0
        right_index = 0
        while left_index < left.length && right_index < right.length
          left_range = left[left_index]
          right_range = right[right_index]
          lo = [left_range.first, right_range.first].max
          hi = [left_range.last, right_range.last].min
          result << [lo, hi] if lo <= hi
          if left_range.last < right_range.last
            left_index += 1
          else
            right_index += 1
          end
        end
        result
      end

      def parse_escape
        @escaped_value = false
        @escaped_byte = false
        @last_ranges = nil
        char = advance_raw
        raise_syntax("trailing backslash") unless char
        if ESCAPES.key?(char)
          @escaped_value = true
          @last_codepoint = ESCAPES.fetch(char)
          return
        end
        if @class_depth.positive? && %w[A B G z Z K g X].include?(char)
          raise unsupported("\\#{char}",
                            "inside a character class this is a literal character: rewrite rule(/[\\#{char}]/) as rule(/[#{char}]/); keep the action")
        end
        case char
        when "d", "D", "w", "W", "s", "S", "h", "H"
          ranges = @without_word && char.casecmp?("w") ? [] : shorthand_ranges(char)
          @last_ranges = ranges
          nil
        when "p", "P"
          expect("{")
          raw_name = read_until("}")
          name = raw_name.delete_prefix("^")
          raise CompileError, "unknown Unicode property: #{name}" unless Unicode::Property.known?(name)
          inverted = (char == "P") ^ (raw_name != name)
          # In a class, Ruby folds the characters without the property. Alone, it inverts the folded property.
          ranges = if inverted && ignorecase? && @class_depth.positive?
            complement_ranges(Unicode::Property.ranges(name))
          else
            [[AST::Property, inverted, name, ignorecase?]]
          end
          @last_ranges = ranges
          nil
        when "x"
          if consume?("{")
            assign_codepoint(read_until("}"))
          else
            assign_byte(read_exact(@source[@index + 1]&.match?(/\h/) ? 2 : 1).to_i(16))
          end
          nil
        when "u"
          digits = if consume?("{")
            value = read_until("}")
            value
          else
            read_exact(4)
          end
          assign_codepoint(digits)
          nil
        when "b"
          @escaped_value = true
          @last_codepoint = 0x08
        when "G"
          raise unsupported("\\G",
                            'at the start of a rule, rewrite rule(/\Ga/) as rule(/a/); keep the action; rules already match at the current lexer position; interior \G needs a separate rewrite')
        when "z", "Z"
          raise unsupported("\\#{char}",
                            "for input without line feeds, rewrite rule(/a\\#{char}/) as rule(/a$/); keep the action; line boundaries differ from string boundaries")
        when "K"
          raise unsupported("\\K",
                            'for /a\Kb/ in :initial, use rule(/a/, followed_by: /b/) { begin_state :suffix }; state(:suffix) { rule(/b/) { begin_state :initial; emit :B } }; keep the action on the suffix rule after returning to :initial; choose an unused state name')
        when "g"
          raise unsupported("\\g",
                            'for this non-recursive call, rewrite rule(/(a|b)\g<1>/) as rule(/[ab]{2}/); keep the action; recursive calls need a parser or state stack')
        when "c", "C", "M"
          starting = @index - 2
          @index -= 1
          byte = read_escaped_byte
          reject_recompiled_control(@source[starting...@index])
          assign_byte(byte)
        when "0".."9"
          parse_numbered_escape(char)
        when "k"
          closer = { "<" => ">", "'" => "'" }[advance_raw]
          reject_backreference("backreferences") if @class_depth.positive? || !closer
          add_reference(read_until(closer), "backreferences")
        when "R", "\t".."\r", " ".."/", ":".."@", "[".."`", "{".."~"
          @escaped_value = true
          @last_codepoint = literal_codepoint(char)
        else
          raise unsupported("unknown escape \\#{char}",
                            'if q is literal, rewrite rule(/\q/) as rule(/q/); otherwise use a supported escape; keep the action')
        end
      end

      def parse_linebreak(starting)
        location = span(starting)
        cr = AST::CodepointRange.new(lo: 0x0d, hi: 0x0d, loc: location)
        lf = AST::CodepointRange.new(lo: 0x0a, hi: 0x0a, loc: location)
        condition = AST::NotNextLineFeed.new(loc: location)
        crlf = AST::Seq.new(children: [cr, lf], loc: location)
        lone_cr = AST::Seq.new(children: [cr, condition], loc: location)
        ranges = [[0x0a, 0x0c]]
        ranges.push([0x85, 0x85], [0x2028, 0x2029]) unless @encoding == Encoding::BINARY
        singles = AST::CharClass.new(ranges: ranges, negated: false, loc: location)
        AST::Alt.new(children: [crlf, lone_cr, singles], loc: location)
      end

      def parse_numbered_escape(first)
        starting = @index - 1
        octal = octal_digits(starting)
        byte = octal&.to_i(8)
        # Ruby preserves decimal references for ASCII escapes after preprocessing raw bytes.
        if first != "0" && @class_depth.zero? && (!byte || byte < 0x80)
          decimal = /\G[0-9]+/.match(@source, starting)[0]
          maximum = @capture_count.clamp(9, MAX_BACKREFERENCE)
          if decimal.to_i <= maximum
            @index = starting + decimal.length
            return add_reference(decimal, "\\#{decimal}")
          end
        end

        if octal
          @index += octal.length - 1
          assign_byte(byte)
        else
          @escaped_value = true
          @last_codepoint = first.ord
        end
      end

      # An ASCII-only Regexp.new source is recompiled for other subject encodings,
      # and the recompiled regexp reads \c? as 0x7f and numeric escapes after \c differently.
      def reject_recompiled_control(escape)
        return if @options.anybits?(::Regexp::FIXEDENCODING) || !escape.match?(/\A\\(?:c|C-)(?:\?|\\[0-7x])/)

        raise unsupported(escape,
                          'Ruby reads it differently after matching a non-ASCII subject; for DEL, which /\c?/ means in a regexp literal, rewrite rule(Regexp.new(\'\c?\')) as rule(/\x7F/); keep the action; other escapes need the hexadecimal code of the intended byte')
      end

      def reject_backreference(feature, note = nil)
        raise unsupported(feature,
                          'for a capture limited to a or b, rewrite rule(/(a|b)\1/) as rule(/(?:aa|bb)/) and keep the action; otherwise split the rule into states and compare matched text in actions',
                          note: note)
      end

      def add_reference(target, feature)
        @reference = Reference.new(target: target, preceding: @capture_count, ignorecase: ignorecase?, feature: feature)
        @references << @reference
        nil
      end

      def reference_group(reference)
        target = reference.target
        unless target.match?(/\A-?[0-9]+\z/)
          matches = @groups.select { |group| group.name == target }
          return matches.first if matches.one?

          return
        end
        return if @groups.any?(&:name)

        number = Integer(target, 10)
        return if number.zero?

        number += reference.preceding + 1 if number.negative?
        @groups[number - 1] if number.positive?
      end

      # A capture that matches exactly once before its references, from a
      # bounded set of strings, becomes one branch per string. The capture
      # matches its string exactly; each reference applies its own case flag.
      def expand_references(root)
        groups = {}.compare_by_identity
        @references.each { |reference| groups[reference] = reference_group(reference) || reject_backreference(reference.feature) }
        @capture_offsets&.clear if @references.any? { |reference| reference.target.match?(/\A-?[0-9]+\z/) }
        captured = {}.compare_by_identity
        groups.each_value { |group| captured[group.node] = group }
        captures = captured.values
        positions = node_positions(root)
        @references.each do |reference|
          capture = positions[groups.fetch(reference).node]
          next if root.is_a?(AST::Seq) && capture && capture[1] < positions.fetch(reference).first &&
                  capture[2].all? { |node| node.is_a?(AST::Seq) || node.is_a?(AST::NamedCapture) } &&
                  capture[2].none? { |node| captured.key?(node) }

          reject_backreference(reference.feature)
        end

        @reference_work = MAX_REFERENCE_WORK
        strings = captures.map do |group|
          bounded_capture_strings(group, @references.find { |reference| groups[reference].equal?(group) }.feature)
        end
        @references.each do |reference|
          next unless reference.ignorecase && @encoding != Encoding::BINARY

          units = strings.fetch(captures.index { |group| group.equal?(groups.fetch(reference)) }).flatten
          reject_backreference(reference.feature) if units.any? { |unit| unit >= 0x80 }
        end
        if strings.reduce(1) { |product, list| product * list.size } > MAX_REFERENCE_EXPANSION
          reject_backreference(@references.first.feature,
                               "the referenced captures combine into more than #{MAX_REFERENCE_EXPANSION} alternatives")
        end

        top = lambda do |node|
          element = positions.fetch(node)[2][1] || node
          root.children.index { |child| child.equal?(element) }
        end
        first, last = (captures.map { |group| top.call(group.node) } + @references.map { |reference| top.call(reference) }).minmax
        slice = root.children[first..last]
        location = reference_loc(slice.first, captured).begin...reference_loc(slice.last, captured).end
        branches = strings.first.product(*strings.drop(1)).map do |choice|
          chosen = {}.compare_by_identity
          captures.each_with_index { |group, index| chosen[group.node] = [group, choice[index]] }
          children = slice.map { |child| substitute_references(child, chosen, groups) }
          children.one? ? children.first : AST::Seq.new(children: children, loc: location)
        end
        alternatives = branches.one? ? branches.first : AST::Alt.new(children: branches, loc: location)
        children = root.children[0...first] + [alternatives] + root.children[(last + 1)..]
        children.one? ? children.first : AST::Seq.new(children: children, loc: root.loc)
      end

      def node_positions(root)
        positions = {}.compare_by_identity
        counter = 0
        visit = lambda do |node, ancestors|
          first = counter += 1
          children = case node
          when AST::Seq, AST::Alt then node.children
          when AST::Star, AST::Repeat, AST::Absence, AST::Lookahead, AST::Lookbehind, AST::NamedCapture then [node.child]
          else []
          end
          children.each { |child| visit.call(child, ancestors + [node]) }
          positions[node] = [first, counter += 1, ancestors]
        end
        visit.call(root, [])
        positions
      end

      def bounded_capture_strings(group, feature)
        content = group.node.is_a?(AST::NamedCapture) ? group.node.child : group.node
        note = catch(:reference_bound) { return capture_strings(content) || reject_backreference(feature) }
        reject_backreference(feature, note)
      end

      # Returns nil for contents that cannot be enumerated. Each intermediate
      # set is a subset of the final set or maps into it by appending a fixed
      # suffix, so exceeding a bound early proves the capture exceeds it.
      def capture_strings(node)
        case node
        when AST::Empty then [[]]
        when AST::CodepointRange, AST::ByteRange then unit_strings([[node.lo, node.hi]])
        when AST::CharClass
          unit_strings(node.ranges) unless node.negated || node.ranges.any? { |range| range.first.is_a?(Module) }
        when AST::Seq
          node.children.reduce([[]]) do |prefixes, child|
            suffixes = capture_strings(child)
            break unless suffixes

            concatenations(prefixes, suffixes)
          end
        when AST::Alt
          node.children.reduce([]) do |all, child|
            alternatives = capture_strings(child)
            break unless alternatives

            limit_reference_strings!(all | alternatives)
          end
        when AST::Repeat
          repeated_strings(node) if node.maximum
        end
      end

      def repeated_strings(node)
        once = capture_strings(node.child)
        return unless once

        power = [[]]
        result = node.minimum.zero? ? [[]] : []
        node.maximum.times do |count|
          power = concatenations(power, once)
          result = limit_reference_strings!(result | power) if count + 1 >= node.minimum
        end
        result
      end

      # Checks length and work before building the product.
      def concatenations(prefixes, suffixes)
        bytes = longest_reference_bytes(prefixes) + longest_reference_bytes(suffixes)
        throw :reference_bound, "a referenced capture can match a string longer than #{MAX_REFERENCE_BYTES} bytes" if
          bytes > MAX_REFERENCE_BYTES

        charge_reference_work!(prefixes.size * suffixes.size)
        limit_reference_strings!(prefixes.product(suffixes).map { |prefix, suffix| prefix + suffix }.uniq)
      end

      def unit_strings(ranges)
        merged = ranges.sort.each_with_object([]) do |(lo, hi), result|
          if result.last && lo <= result.last[1] + 1
            result.last[1] = [result.last[1], hi].max
          else
            result << [lo, hi]
          end
        end
        count = merged.sum { |lo, hi| hi - lo + 1 }
        limit_reference_count!(count)
        charge_reference_work!(count)
        merged.flat_map { |lo, hi| (lo..hi).map { |unit| [unit] } }
      end

      def limit_reference_strings!(strings)
        limit_reference_count!(strings.size)
        strings
      end

      def limit_reference_count!(count)
        return if count <= @reference_limit

        throw :reference_bound, "a referenced capture can match more than #{@reference_limit} strings; " \
                                "option max_backreference_expansion: raises this count up to #{MAX_REFERENCE_EXPANSION}"
      end

      def charge_reference_work!(count)
        @reference_work -= count
        throw :reference_bound, "enumerating the referenced captures exceeds the work limit" if @reference_work.negative?
      end

      def longest_reference_bytes(strings)
        return strings.map(&:size).max || 0 if @encoding == Encoding::BINARY

        strings.map { |units| units.sum { |unit| unit < 0x80 ? 1 : [unit].pack("U").bytesize } }.max || 0
      end

      def substitute_references(node, chosen, groups)
        if node.is_a?(Reference)
          _, units = chosen.fetch(groups.fetch(node).node)
          return reference_literal(units, node.ignorecase, node.loc)
        end
        if chosen.key?(node)
          group, units = chosen.fetch(node)
          literal = reference_literal(units, false, group.loc)
          return node.is_a?(AST::NamedCapture) ? AST::NamedCapture.new(opening: node.opening, child: literal) : literal
        end

        case node
        when AST::Seq, AST::Alt
          node.dup.tap { |copy| copy.children = node.children.map { |child| substitute_references(child, chosen, groups) } }
        when AST::Star, AST::Repeat, AST::Absence, AST::Lookahead, AST::Lookbehind, AST::NamedCapture
          node.dup.tap { |copy| copy.child = substitute_references(node.child, chosen, groups) }
        else
          node
        end
      end

      def reference_literal(units, ignorecase, location)
        nodes = units.map do |unit|
          if ignorecase
            AST::CharClass.new(ranges: fold_ranges([[unit, unit]]), negated: false, loc: location)
          elsif @encoding == Encoding::BINARY && unit >= 0x80
            AST::ByteRange.new(lo: unit, hi: unit, loc: location)
          else
            AST::CodepointRange.new(lo: unit, hi: unit, loc: location)
          end
        end
        return AST::Empty.new(loc: location) if nodes.empty?

        nodes.one? ? nodes.first : AST::Seq.new(children: nodes, loc: location)
      end

      def reference_loc(node, captured)
        return captured[node].loc if captured.key?(node)

        node.is_a?(AST::NamedCapture) ? reference_loc(node.child, captured) : node.loc
      end

      def shorthand_ranges(char)
        if @unicode && @encoding != Encoding::BINARY
          property = { "d" => "Nd", "w" => "Word", "s" => "Space" }.fetch(char.downcase, nil)
          return [[AST::Property, char == char.upcase, property, ignorecase?]] if property
        end

        base = {
          "d" => [[48, 57]],
          "w" => [[48, 57], [65, 90], [95, 95], [97, 122]],
          "s" => [[9, 13], [32, 32]],
          "h" => [[48, 57], [65, 70], [97, 102]]
        }.fetch(char.downcase)
        return base unless char == char.upcase

        complement_ranges(base)
      end

      def complement_ranges(ranges)
        out = []
        cursor = 0
        ranges.sort.each do |lo, hi|
          out << [cursor, lo - 1] if cursor < lo
          cursor = hi + 1
        end
        out << [cursor, 0x10ffff] if cursor <= 0x10ffff
        out
      end

      def parse_anchor
        starting = @index
        char = advance
        return AST::Anchor.new(kind: :bol, loc: span(starting)) if char == "^"

        AST::Anchor.new(kind: :eol, loc: span(starting))
      end

      def validate_anchor_positions(node)
        anchors = AST.anchors(node)
        return if anchors.empty?

        trailing = node.is_a?(AST::Seq) ? node.children.reverse_each.find { |part| !part.is_a?(AST::Empty) } : node
        anchors.each { |anchor| anchor.kind = :line_end if anchor.kind == :eol && !anchor.equal?(trailing) }

        leading = node.is_a?(AST::Seq) ? node.children.find { |part| !part.is_a?(AST::Empty) } : node
        anchors.each { |anchor| anchor.kind = :line_start if anchor.kind == :bol && !anchor.equal?(leading) }
      end

      def lazy_repeat(atom, minimum, starting)
        raise unsupported("lazy quantifier followed by a quantifier", LAZY_HELP) if ["?", "+", "*"].include?(current) || INTERVAL.match?(@source, @index)

        repeat = AST::Repeat.new(child: atom, minimum: minimum, maximum: nil, loc: span(starting))
        @lazy_repeats[repeat] = true
        repeat
      end

      def lower_lazy_repeats(node)
        lowered = if node.is_a?(AST::Alt)
          AST::Alt.new(children: node.children.map { |child| lower_lazy_repeat(child) }, loc: node.loc)
        else
          lower_lazy_repeat(node)
        end
        reject_lazy_repeat unless @lazy_repeats.empty?
        lowered
      end

      def reject_lazy_repeat
        raise unsupported("lazy quantifier outside a final repeat before terminators of one length", LAZY_HELP)
      end

      # Ruby ends P X*? T at the first T to start. When every T has one length, that T is also the
      # first to end, so the tail is the shortest X* T: the language (X* T) ∩ upto(T). P and each X must
      # end at one place, so no match of them can be the start of another one.
      def lower_lazy_repeat(node)
        prefix, repeat, terminator = lazy_parts(node)
        return node unless repeat
        return stop_before(prefix, repeat, *terminator) if stops_before?(prefix, repeat, terminator)

        reject_lazy_repeat if @named_capture || !fixed_width(terminator)&.positive? ||
                              !(one_character?(prefix, repeat, terminator) || single_endings?(prefix, repeat.child))
        @lazy_repeats.delete(repeat)
        reject_multi_character_folds(node, prefix, repeat, terminator) unless @encoding == Encoding::BINARY

        character = repeat.child
        x = excerpt([character])
        t = excerpt(terminator)
        heads = [excerpt(prefix), (x if repeat.minimum == 1)].compact.reject(&:empty?)
        lowered = (heads.map { |head| "`#{head}`" } + ["((`#{x}`* · `#{t}`) ∩ upto(`#{t}`))"]).join(" · ")
        tail = AST::Seq.new(children: [AST::Star.new(child: character, loc: repeat.loc), *terminator], loc: repeat.loc)
        head = repeat.minimum == 1 ? [character] : []
        AST::Seq.new(children: [*prefix, *head, AST::FirstEnding.new(tail, lowered)], loc: span(0))
      end

      def stops_before?(prefix, repeat, following)
        following in [AST::Lookahead => ahead] and
          !ahead.negative && @references.empty? && !@named_capture && single_endings?(prefix, repeat.child)
      end

      # P X*? (?=T) is P (?:(?!T)X)* (?=T): the match does not include T, so it can only end at one place.
      def stop_before(prefix, repeat, ahead)
        @lazy_repeats.delete(repeat)
        guard = AST::Lookahead.new(child: ahead.child, negative: true, loc: ahead.loc)
        guarded = AST::Seq.new(children: [guard, repeat.child], loc: repeat.loc)
        head = repeat.minimum == 1 ? [repeat.child] : []
        AST::Seq.new(children: [*prefix, *head, AST::Star.new(child: guarded, loc: repeat.loc), ahead], loc: span(0))
      end

      def lazy_parts(node)
        items = sequence_items(node)
        index = items.index { |item| @lazy_repeats.key?(item) }
        [items.take(index), items[index], items.drop(index + 1)] if index
      end

      def one_character?(prefix, repeat, terminator)
        prefix.all? { |item| @literals.key?(item) } && fixed_width([repeat.child]) == 1 && fixed_width(terminator)&.positive?
      end

      def single_endings?(prefix, repeated)
        # Ruby's /i can match one character as several.
        return false unless @folded.empty? || @encoding == Encoding::BINARY

        consuming = prefix.grep_v(AST::Anchor).grep_v(AST::WordBoundary).grep_v(AST::Lookahead).grep_v(AST::Lookbehind)
        !AST.nullable?(repeated) && [AST::Seq.new(children: consuming), repeated].all? do |node|
          AtomicGroups.new(node, {}) { |leaf| leaf_ranges(leaf) }.prefix_free?
        end
      end

      # Ruby's /i also matches ß as ss, and ss inside one literal string as ß. Flexr folds one character to
      # one character, so the lazy end matches Ruby's only when no folded node can take part in such a fold.
      def reject_multi_character_folds(node, prefix, repeat, terminator)
        offenders = []
        example = nil
        [*prefix, repeat.child, *leaves(terminator)].each do |item|
          next unless @folded.key?(item)

          _, target = Unicode::CaseFold::FULL.find { |point, _| covers?(item, point) }
          next unless target

          offenders << item
          example ||= [target.pack("U*"), excerpt([item])]
        end
        [prefix, terminator].each do |nodes|
          adjacent_leaves(nodes).last.each do |pair|
            next unless pair.all? { |item| @literals.key?(item) && @folded.key?(item) }

            next unless (source = multiple_fold(pair))

            offenders.concat(pair)
            example ||= [[source].pack("U"), excerpt(pair)]
          end
        end
        return if offenders.empty?

        offenders = offenders.uniq(&:object_id).sort_by { |item| item.loc.begin }
        in_prefix = prefix.any? { |item| offenders.any? { |offender| offender.equal?(item) } }
        lost, written = example
        rewrite = case_sensitive_rewrite(node, offenders, in_prefix, repeat)
        help = "Ruby's /i also lets `#{written}` match `#{lost}`, but flexr folds case one character at a time; "
        help += if rewrite
          "if the token does not need to match `#{lost}`, rewrite rule(#{regexp_text(@source)}) as " \
            "rule(#{regexp_text(rewrite)}); keep the action"
        else
          lookahead = " and write the rule without *? as in rule(/x(?:(?!end|n).)*(?:end|n)/)" if in_prefix
          "list the cases of #{offenders.map { |item| "`#{excerpt([item])}`" }.join(', ')} under (?-i:...)" \
            "#{lookahead}; keep the action"
        end
        raise unsupported("lazy quantifier where /i can fold one character to several", help)
      end

      def multiple_fold(pair)
        source, = Unicode::CaseFold::FULL.find { |_, target| covers?(pair.first, target[0]) && covers?(pair.last, target[1]) }
        source
      end

      # The leaves that a node can start with, those that it can end with, every pair of leaves that can be next to each
      # other, and whether the node can be empty.
      def neighbors(node)
        case node
        when AST::Seq
          node.children.reduce([[], [], [], true]) do |(first, last, pairs, empty), child|
            head, tail, inner, nullable = neighbors(child)
            [empty ? first + head : first, nullable ? last + tail : tail, pairs + inner + last.product(head), empty && nullable]
          end
        when AST::Alt
          parts = node.children.map { |child| neighbors(child) }
          [0, 1, 2].map { |index| parts.flat_map { |part| part[index] } } << parts.any?(&:last)
        when AST::Star, AST::Repeat
          first, last, pairs, nullable = neighbors(node.child)
          [first, last, pairs + last.product(first), nullable || node.is_a?(AST::Star) || node.minimum.zero?]
        when AST::NamedCapture then neighbors(node.child)
        when AST::Empty, AST::Anchor then [[], [], [], true]
        when AST::ByteRange, AST::CodepointRange, AST::CharClass then [[node], [node], [], false]
        else throw :unknown
        end
      end

      def leaves(nodes)
        nodes.flat_map { |node| node.is_a?(AST::Seq) || node.is_a?(AST::Alt) ? leaves(node.children) : [node] }
      end

      # Returns the first leaves, the last leaves, and each pair of adjacent leaves of fixed-width nodes.
      def adjacent_leaves(nodes)
        nodes.reduce([nil, [], []]) do |(first, last, pairs), node|
          head, tail, inner = case node
          when AST::Seq then adjacent_leaves(node.children)
          when AST::Alt then node.children.map { |child| adjacent_leaves([child]) }.transpose.map { |part| part.flatten(1) }
          else [[node], [node], []]
          end
          [first || head, tail, pairs + inner + last.product(head)]
        end
      end

      def covers?(node, point)
        ranges = (@case_ranges ||= {}.compare_by_identity)[node] ||= materialize_class_ranges(node.ranges, negated: node.negated)
        ranges.any? { |lo, hi| point.between?(lo, hi) }
      end

      # Lists the one-character cases of each offending node under (?-i:...). A literal prefix cannot hold
      # those classes, so a changed prefix gets the form P(?:(?!T)X)*T, which also ends at the first T.
      def case_sensitive_rewrite(node, offenders, in_prefix, repeat)
        return case_sensitive_text(offenders, 0...@source.bytesize) unless in_prefix
        return unless node.is_a?(AST::Seq) && node.children.any? { |child| child.equal?(repeat) }

        prefix = case_sensitive_text(offenders, 0...repeat.loc.begin)
        character = case_sensitive_text(offenders, repeat.loc.begin...(repeat.loc.end - 2))
        terminator = case_sensitive_text(offenders, repeat.loc.end...@source.bytesize)
        return unless prefix && character && terminator

        "#{prefix}#{character if repeat.minimum == 1}(?:(?!#{terminator})#{character})*#{terminator}"
      end

      # Returns nil when a class has too many cases to list.
      def case_sensitive_text(offenders, range)
        text = @source.byteslice(range).b
        inside = offenders.select { |item| item.loc.begin >= range.begin && item.loc.end <= range.end }
        inside.slice_when { |left, right| left.loc.end != right.loc.begin }.reverse_each do |group|
          classes = group.map do |item|
            ranges = @case_ranges.fetch(item)
            return nil if ranges.sum { |lo, hi| hi - lo + 1 } > 8

            "[#{ranges.flat_map { |lo, hi| (lo..hi).map { |point| class_character(point) } }.join}]"
          end
          text[(group.first.loc.begin - range.begin)...(group.last.loc.end - range.begin)] = "(?-i:#{classes.join})".b
        end
        text.force_encoding(Encoding::UTF_8)
      end

      def class_character(point)
        character = [point].pack("U")
        character.match?(/\A[[:alnum:]]\z/) ? character : format("\\u{%X}", point)
      end

      def regexp_text(source)
        ::Regexp.new(source, @initial_options & (::Regexp::IGNORECASE | ::Regexp::MULTILINE | ::Regexp::EXTENDED)).inspect
      rescue RegexpError
        "/#{source}/"
      end

      def sequence_items(node)
        return node.children.flat_map { |child| sequence_items(child) } if node.is_a?(AST::Seq)

        node.is_a?(AST::Empty) ? [] : [node]
      end

      def fixed_width(nodes)
        widths = nodes.map do |node|
          case node
          when AST::CodepointRange, AST::ByteRange, AST::CharClass then 1
          when AST::Seq then fixed_width(node.children)
          when AST::Alt
            branches = node.children.map { |child| fixed_width([child]) }.uniq
            branches.first if branches.length == 1
          end
        end
        widths.sum unless widths.include?(nil)
      end

      def excerpt(nodes)
        nodes.map do |node|
          text = @source.byteslice(node.loc)
          node.is_a?(AST::Alt) || node.is_a?(AST::Seq) ? "(?:#{text})" : text
        end.join
      end

      def reject_postfix_quantifier
        return unless ["?", "+"].include?(current)

        raise unsupported("lazy or possessive quantifier",
                          'for unescaped single-line quoted text, use a negated character class: rule(/"[^"\n]*"/); keep the action; removing lazy or possessive modifiers can change matches')
      end

      def merge_ranges(ranges)
        properties, concrete = ranges.partition { |range| range.first.is_a?(Module) }
        merged = concrete.sort_by(&:first).each_with_object([]) do |range, result|
          if result.empty? || range.first > result.last.last + 1
            result << range.dup
          else
            result.last[1] = [result.last.last, range.last].max
          end
        end
        merged + properties
      end

      def current
        skip_ignored if @class_depth.zero?
        @source[@index]
      end

      def advance
        skip_ignored if @class_depth.zero?
        advance_raw
      end

      def skip_ignored
        loop do
          skip_extended_space if @options.anybits?(::Regexp::EXTENDED)
          break unless @source[@index] == "(" && (comment = @source.match(/\G\(\?#(?:\\.|[^\\)])*\)/m, @index))

          @index = comment.end(0)
        end
      end

      def advance_raw
        char = @source[@index]
        @index += 1 if char
        char
      end

      def consume?(value)
        return false unless @source[@index, value.length] == value

        @index += value.length
        true
      end

      def expect(value)
        return if consume?(value)

        raise_syntax("expected `#{value}`")
      end

      def peek_prefix?(value)
        @source[@index, value.length] == value
      end

      def read_number
        start = @index
        advance while current&.match?(/[0-9]/)
        return nil if start == @index

        @source[start...@index].to_i
      end

      def read_exact(count)
        value = @source[@index, count]
        raise_syntax("invalid escape") unless value&.length == count && value.match?(/\A[0-9a-fA-F]+\z/)
        @index += count
        value
      end

      def read_until(terminator)
        start = @index
        finish = @source.index(terminator, @index)
        raise_syntax("unterminated escape") unless finish
        @index = finish + terminator.length
        @source[start...finish]
      end

      def eof?
        @index >= @source.length
      end

      def diagnostic(code, message, help: nil)
        Diagnostics.error(code, message, help: help)
      end

      def raise_diagnostic(diagnostic)
        raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
      end

      def raise_syntax(message)
        raise CompileError.new(message, diagnostic: diagnostic("FLEXR-E001", message))
      end

      def unsupported(feature, help, note: nil)
        diagnostic = Diagnostics.error("FLEXR-E014", "#{feature} is not supported by flexr", help: help, note: note)
        raise UnsupportedRegexpError.new(diagnostic.message, diagnostic: diagnostic)
      end

      def read_codepoint
        @last_codepoint
      end

      # A binary lexer reads bytes, so a character that UTF-8 encodes as several bytes never matches as written.
      def literal_codepoint(char)
        return char.ord unless @encoding == Encoding::BINARY && char.bytesize > 1

        bytes = char.bytes.map { |byte| format('\\x%02X', byte) }.join
        raise_diagnostic(diagnostic("FLEXR-E018", "character #{char.inspect} cannot be used with encoding BINARY",
                                    help: "write its bytes as #{bytes} in a rule file, or as /#{bytes}/n in Ruby"))
      end

      def assign_codepoint(digits)
        raise_syntax("invalid escape") unless digits.match?(/\A[0-9a-fA-F]+\z/)

        codepoint = digits.to_i(16)
        raise_syntax("invalid Unicode codepoint") if codepoint > 0x10ffff || codepoint.between?(0xd800, 0xdfff)

        @escaped_value = true
        @last_codepoint = codepoint
      end

      def octal_digits(starting)
        @source[starting, 3][/\A[0-7]+/]
      end

      def read_byte_escape
        raise_syntax("too short escaped multibyte character") unless consume?("\\")

        read_escaped_byte
      end

      # Ruby's regexp preprocessor reads these escapes, including \c? as 0x1f.
      # Regexp literals arrive already rewritten as \x escapes.
      def read_escaped_byte
        control = false
        meta = false
        loop do
          char = advance_raw
          raise_syntax("too short escape sequence") unless char
          code = case char
          when "M"
            raise_syntax("duplicate meta escape") if meta
            meta = true
            target = @source[@index + 1]
            raise_syntax("too short meta escape") unless @source[@index] == "-" && target&.ascii_only?
            @index += 2
            next if target == "\\"

            target.ord
          when "C", "c"
            raise_syntax("too short control escape") if char == "C" && advance_raw != "-"
            raise_syntax("duplicate control escape") if control
            control = true
            target = advance_raw
            raise_syntax("too short control escape") unless target&.ascii_only?
            next if target == "\\"

            target.ord
          when "x"
            digits = @source[@index, 2][/\A\h+/]
            raise_syntax("invalid hex escape") unless digits
            @index += digits.length
            digits.to_i(16)
          when "0".."7"
            digits = octal_digits(@index - 1)
            @index += digits.length - 1
            digits.to_i(8)
          else
            { "\\" => 0x5c, **ESCAPES }.fetch(char) { raise_syntax("unexpected escape sequence") }
          end
          raise_syntax("invalid escape code") if code > 0xff
          code &= 0x1f if control
          code |= 0x80 if meta
          return code
        end
      end

      def assign_byte(byte)
        raise_syntax("invalid byte escape") if byte > 0xff

        if @encoding == Encoding::BINARY && (!ignorecase? || byte >= 0x80)
          @escaped_byte = true
          @last_byte = byte
          return
        end

        length = case byte
        when 0x00..0x7f then 1
        when 0xc2..0xdf then 2
        when 0xe0..0xef then 3
        when 0xf0..0xf4 then 4
        else 0
        end
        bytes = [byte]
        (length - 1).times { bytes << read_byte_escape }
        value = bytes.pack("C*").force_encoding(Encoding::UTF_8)
        raise_syntax("invalid multibyte escape") unless length.positive? && value.valid_encoding?

        @escaped_value = true
        @last_codepoint = value.ord
      end

      def ignorecase?
        @options.anybits?(::Regexp::IGNORECASE)
      end

      def skip_extended_space
        loop do
          @index += 1 while @source[@index]&.match?(/\s/)
          break unless @source[@index] == "#"

          @index += 1
          @index += 1 while @source[@index] && @source[@index] != "\n"
        end
      end

      def span(starting, ending = @index)
        @byte_offsets.fetch(starting)...@byte_offsets.fetch(ending)
      end
    end
  end
end
