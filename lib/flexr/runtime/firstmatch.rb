# frozen_string_literal: true

module Flexr
  module Runtime
    module Firstmatch
      private

      # The regexp that stands for a pattern whose character classes use the Unicode version of Flexr, or true if a
      # StringScanner cannot match it.
      def reference_regexp(pattern)
        unicode = @config.options[:unicode] == true
        return false unless Regexp::Matcher.reference?(pattern, encoding: @config.encoding, unicode: unicode)

        regexp = Unicode::ReferenceRegexp.compiled(pattern, encoding: @config.encoding, options: pattern.options, unicode: unicode,
                                                            max_backreference_expansion: @config.options[:max_backreference_expansion])
        [Encoding::US_ASCII, @config.encoding].include?(regexp.encoding) ? regexp : true
      rescue CompileError, RegexpError, ArgumentError, EncodingError
        true
      end

      # Defines scan_firstmatch. Standalone lexers embed the generated method instead of the kernel.
      ScanKernel.define(self, :firstmatch) if defined?(ScanKernel)

      def firstmatch_candidates
        @firstmatch_candidates ||= @rules.sort_by(&:index).map do |rule|
          patterns = rule.patterns.each_with_index.map do |pattern, index|
            regexp = regexp_pattern(pattern)
            [regexp, (pattern if pattern.is_a?(String)), rule.pattern_conditions.fetch(index), rule.contextual_patterns&.[](index),
             reference_regexp(regexp)]
          end
          [rule, patterns]
        end
      end

      # Ruby and Flexr can disagree on other characters, whose classes depend on the Unicode version.
      def firstmatch_rules(machine, buffer, position)
        # An error token of one byte can end inside a character, whose other bytes a StringScanner would match.
        return [] unless @lexer.utf8_boundary?(position)

        byte = buffer.getbyte(position) if machine.first_rules && buffer.eof_loaded? && !@lexer.scan_steps_guarded?
        return firstmatch_candidates unless byte && byte < 0x80

        indexes = machine.first_rules.fetch(machine.dfa.ec[byte])
        (@firstmatch_rules ||= {}.compare_by_identity)[indexes] ||=
          firstmatch_candidates.select { |rule, _| indexes.include?(rule.index) }
      end

      # Matches rules that need only their regexp and line anchors. Returns false at a rule that needs more.
      def scan_plain_rules(machine, buffer, position)
        return false if !buffer.eof_loaded? || @lexer.scan_steps_guarded? || @lexer.token_limit_required?
        return false unless (scanner = source_scanner(buffer)) && (byte = buffer.getbyte(position))

        if byte >= 0x80
          return unless @lexer.utf8_boundary?(position)

          byte = nil
        end
        tables = (@plain_rules ||= {}.compare_by_identity)[machine] ||= {}
        rules = tables[byte] ||= plain_rules(firstmatch_rules(machine, buffer, position))
        scanner.pos = position
        rules.each do |regexp, rule, contextual, anchors|
          return false unless regexp
          next if anchors&.bol_only && !@lexer.__flexr_beginning_of_line_at?(position, @lexer.byte_pos)

          return false if contextual && buffer.bytesize - position > @lexer.max_lookahead_size

          if contextual && !rule.trailing
            return false unless (whole = context_scanner(buffer))

            whole.pos = position
            size = whole.match?(regexp)
          else
            size = scanner.match?(regexp)
          end
          next unless size
          next if anchors&.end_anchor && !anchors.valid_end?(buffer.getbyte(position + size))

          cursor = position + size
          trailing_size = trailing_length(rule, buffer, cursor) if rule.trailing
          next if rule.trailing && trailing_size.nil?

          match = reusable_match(rule, position, cursor, cursor + (trailing_size || 0))
          # Captures are read again from the token when an action asks for them.
          match.capture = rule.capture_patterns&.first
          return match
        end
        nil
      rescue ArgumentError, RegexpError
        false
      end

      def plain_rules(candidates)
        candidates.filter_map do |rule, patterns|
          next unless rule_active?(rule)

          regexp, _, condition, context, reference = patterns.first
          regexp = reference if reference.is_a?(::Regexp) && !rule.trailing && (context.nil? || context.replay)
          # This regexp ends with the trailing context. Its \A needs the scanner that starts at the token.
          regexp = (context.regexp unless context.left_context) if rule.trailing && context && !context.replay
          plain = patterns.one? && (!reference || regexp.equal?(reference)) && regexp &&
            [Encoding::US_ASCII, @config.encoding].include?(regexp.encoding)
          [(regexp if plain), rule, context && !context.replay, (condition if condition.bol_only || condition.end_anchor)]
        end
      end

      # A scanner whose assertions see the text before the position. Ruby and Flexr agree on ASCII characters.
      def context_scanner(buffer)
        unless @context_scanner_buffer.equal?(buffer)
          @context_scanner_buffer = buffer
          scanner = ::StringScanner.new(buffer.scan_source, fixed_anchor: true) if
            buffer.scan_source.ascii_only? && ::StringScanner.method_defined?(:fixed_anchor?)
          @context_scanner = scanner
        end
        @context_scanner
      end

      def match_literal(regexp, pattern, buffer, position)
        matches = pattern.each_byte.with_index.all? do |byte, offset|
          incoming = buffer.getbyte(position + offset)
          @lexer.consume_step!
          incoming == byte
        end
        return unless matches

        subject = buffer.byteslice(position, pattern.bytesize).force_encoding(@config.encoding)
        match_stream_pattern(regexp, subject, reference: false)
      end

      # A match that StringScanner found, without the MatchData that only capturing rules read.
      ScannedMatch = Struct.new(:text) do
        def [](_group) = text
        def begin(_group) = 0
      end
      private_constant :ScannedMatch

      # Matches at the position only. Regexp#match would search, and check the encoding of, all remaining input.
      def scan_loaded_source(scanner, pattern, position)
        scanner.pos = position
        ScannedMatch.new(scanner.matched) if scanner.match?(pattern)
      rescue ArgumentError, RegexpError
        nil
      end

      # A plan that includes the trailing context can use its regexp directly if no check depends on reading in order.
      def loaded_trailing?(rule, context, buffer, position)
        rule.trailing && !context.replay && !context.left_context && !rule.capture_patterns && buffer.eof_loaded? &&
          buffer.bytesize - position <= @lexer.max_lookahead_size && !@lexer.scan_steps_guarded? &&
          !@lexer.token_limit_required? && source_scanner(buffer)
      end

      def source_scanner(buffer)
        return @source_scanner if defined?(@source_scanner) && @scanner_buffer.equal?(buffer)

        source = buffer.scan_source if buffer.eof_loaded?
        return unless source

        @scanner_buffer = buffer
        source = source.b unless @lexer.utf8_input?
        @source_scanner = (::StringScanner.new(source) if
          (defined?(::StringScanner) || (defined?(StringScannerSupport) && StringScannerSupport.available?)) &&
            [Encoding::UTF_8, Encoding::US_ASCII, Encoding::BINARY].include?(source.encoding) && source.valid_encoding?)
      end

      def streamed_match(pattern, buffer, position, limit:, rule:, reference: false)
        if reference != true && (scanner = source_scanner(buffer))
          match = scan_loaded_source(scanner, reference || pattern, position)
          return unless match

          ensure_stream_limit!(limit, position, match[0].bytesize, rule)
          return match unless rule.capture_patterns
        end
        loop do
          subject, tail = stream_subject(buffer, position)
          match = match_stream_pattern(pattern, subject, reference: reference)
          ensure_stream_limit!(limit, position, match[0].bytesize, rule) if match
          return match if match && match[0].bytesize < subject.bytesize && !folds_later?(pattern, subject)
          return match if %i[eof invalid].include?(tail)
          return if !match && tail != :incomplete && subject.bytesize >= minimum_match_bytes(pattern) &&
            (subject.empty? || !possible_start?(pattern, subject))
          ensure_stream_limit!(limit, position, subject.bytesize, rule) unless match
          @lexer.consume_step!
          return match unless can_refill_match?(buffer)
        end
      end

      def match_stream_pattern(pattern, subject, reference:)
        Regexp::Matcher.match(pattern, subject, encoding: @config.encoding,
                              unicode: @config.options[:unicode] == true, reference: reference,
                              max_backreference_expansion: @config.options[:max_backreference_expansion])
      end

      def stream_subject(buffer, position)
        return [buffer.byteslice(position...buffer.bytesize).to_s.b, buffer.eof_loaded? ? :eof : :end] unless @lexer.utf8_input?

        # Earlier rules and tokens have already checked the characters up to the cursor.
        checked, from, cursor = @checked_utf8
        from = cursor = position unless checked.equal?(buffer) && position.between?(from, cursor)
        while cursor < buffer.bytesize
          status, length = utf8_status(buffer, cursor)
          break unless status == :complete

          cursor += length
        end
        @checked_utf8 = [buffer, from, cursor]
        tail = if cursor < buffer.bytesize
          utf8_status(buffer, cursor).first
        elsif buffer.eof_loaded?
          :eof
        else
          :end
        end
        subject = buffer.byteslice(position, cursor - position).to_s.dup.force_encoding(Encoding::UTF_8)
        [subject, tail]
      end

      def utf8_status(buffer, position)
        return [:eof, 0] if position >= buffer.bytesize

        first = buffer.getbyte(position)
        return [:complete, 1] if first <= 0x7f
        return [:invalid, 1] unless first.between?(0xc2, 0xf4)

        length = if first <= 0xdf
          2
        elsif first <= 0xef
          3
        else
          4
        end
        return [:incomplete, length] unless buffer.ensure_available?(position + length)
        return [:invalid, length] unless buffer.valid_utf8_at?(position)

        [:complete, length]
      end

      def can_refill_match?(buffer)
        buffer.ensure_available?(buffer.bytesize + 1)
      end

      def minimum_match_bytes(pattern)
        stream_start(pattern).first
      end

      # Whether the next characters can make a match longer that ends before the input that has been read. Other patterns
      # have instructions that decide this.
      def folds_later?(pattern, subject)
        folds = stream_start(pattern).last
        folds == :pattern || (folds == :input && subject.each_codepoint.any? { |point| Unicode::CaseFold::FULL.key?(point) })
      end

      # The fewest bytes that a pattern matches, the characters that it can start with, or nil if they are unknown, and
      # Parser#multiple_folds.
      def stream_start(pattern)
        (@stream_starts ||= {}.compare_by_identity)[pattern] ||= begin
          parser = Regexp::Parser.new(pattern.source, options: pattern.options, encoding: pattern.encoding, unicode: true,
                                                      max_backreference_expansion: @config.options[:max_backreference_expansion])
          ast = parser.parse
          folds = parser.multiple_folds(ast) if @lexer.utf8_input?
          posix_pattern?(pattern) ? [1, nil, folds] : [minimum_ast_bytes(ast), first_ranges(ast), folds]
        rescue CompileError, RegexpError
          [1, nil, nil]
        end
      end

      def regexp_pattern(pattern)
        return pattern if pattern.is_a?(::Regexp)

        ::Regexp.new(::Regexp.escape(pattern.to_s))
      end

      def minimum_ast_bytes(node)
        case node
        when Regexp::AST::Empty, Regexp::AST::Anchor, Regexp::AST::Fail then 0
        when Regexp::AST::ByteRange then 1
        when Regexp::AST::CodepointRange then utf8_length(node.lo)
        when Regexp::AST::CharClass
          ranges = node.ranges.flat_map do |range|
            range.first == Regexp::AST::Property ? property_ranges(range, ignorecase: range[3] == true) : [range]
          end
          ranges = complement_codepoint_ranges(ranges) if node.negated
          ranges.map { |lo, _hi| utf8_length(lo) }.min || 1
        when Regexp::AST::Seq then node.children.sum { |child| minimum_ast_bytes(child) }
        when Regexp::AST::Alt then node.children.map { |child| minimum_ast_bytes(child) }.min || 0
        when Regexp::AST::Repeat then node.minimum * minimum_ast_bytes(node.child)
        else minimum_unknown_bytes(node)
        end
      end

      def minimum_unknown_bytes(node)
        return 0 if node.is_a?(Regexp::AST::Star)

        1
      end

      def possible_start?(pattern, subject)
        _, starts = stream_start(pattern)
        return true unless starts

        character = subject.ord
        starts.any? { |lo, hi| character.between?(lo, hi) } ||
          (@lexer.utf8_input? && (pattern.casefold? || pattern.source.match?(/\(\?[a-z]*i/)) && multiple_fold?(starts, character))
      end

      # Ruby's /i also matches ß as ss, and ss as ß. Only the first character of such a fold is compared.
      def multiple_fold?(starts, character)
        first = Unicode::CaseFold::FULL[character]&.first || Unicode::CaseFold.table.fetch(character, character)
        cases = (@multiple_folds ||= {})[first] ||= begin
          points = Unicode::CaseFold::FULL.filter_map { |point, target| [point, point] if target.first == first }
          points.empty? ? points : points + Unicode::CaseFold.ranges(first, first)
        end
        cases.any? { |first_case, last_case| starts.any? { |lo, hi| lo <= last_case && first_case <= hi } }
      end

      def first_ranges(node)
        case node
        # In UTF-8 input, a byte of a character can be part of any character.
        when Regexp::AST::ByteRange then @lexer.utf8_input? && node.hi >= 0x80 ? [[0x80, 0x10ffff]] : [[node.lo, node.hi]]
        when Regexp::AST::CodepointRange then [[node.lo, node.hi]]
        when Regexp::AST::CharClass
          ranges = node.ranges.flat_map do |range|
            range.first == Regexp::AST::Property ? property_ranges(range, ignorecase: range[3] == true) : [range]
          end
          node.negated ? complement_codepoint_ranges(ranges) : ranges
        when Regexp::AST::Seq
          ranges = []
          node.children.each do |child|
            ranges.concat(first_ranges(child))
            break unless nullable?(child)
          end
          ranges
        when Regexp::AST::Alt
          node.children.flat_map { |child| first_ranges(child) }
        when Regexp::AST::Star, Regexp::AST::Repeat
          first_ranges(node.child)
        else
          []
        end
      end

      def nullable?(node)
        case node
        when Regexp::AST::Empty, Regexp::AST::Anchor, Regexp::AST::Star then true
        when Regexp::AST::Repeat then node.minimum.zero? || nullable?(node.child)
        when Regexp::AST::Seq then node.children.all? { |child| nullable?(child) }
        when Regexp::AST::Alt then node.children.any? { |child| nullable?(child) }
        else false
        end
      end

      def utf8_length(codepoint)
        return 1 if codepoint <= 0x7f
        return 2 if codepoint <= 0x7ff
        return 3 if codepoint <= 0xffff

        4
      end

      def complement_codepoint_ranges(ranges)
        result = []
        cursor = 0
        ranges.sort_by(&:first).each do |lo, hi|
          result << [cursor, lo - 1] if cursor < lo
          cursor = [cursor, hi + 1].max
        end
        result << [cursor, 0x10ffff] if cursor <= 0x10ffff
        result
      end

      def property_ranges(range, ignorecase:)
        ranges = Unicode::Property.ranges(range[2])
        ranges = Unicode::CaseFold.fold(ranges) if ignorecase
        range[1] ? complement_codepoint_ranges(ranges) : ranges
      end

      def posix_pattern?(pattern)
        pattern.is_a?(::Regexp) && pattern.source.match?(/\[:(?:\^)?[a-z]+:\]/)
      end

      def ensure_stream_limit!(limit, position, size, rule)
        if limit == :lookahead
          @lexer.ensure_lookahead_size!(size, rule: rule)
        else
          ensure_token_size!(position + size, position, rule: rule)
        end
      end

      def rule_active?(rule)
        return true if rule.states.include?(:initial) && @lexer.state == :initial

        state = @config.states.fetch(@lexer.state)
        return true if state.inclusive && rule.states.include?(:initial)

        rule.states.include?(@lexer.state)
      end
    end
  end
end
