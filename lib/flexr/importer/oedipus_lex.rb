# frozen_string_literal: true

module Flexr
  class Importer
    class OedipusLex
      REGEXP = %r{\A(/(?:\\.|[^/\\])*/)([a-zA-Z]*)(?:\s+(\S.*))?\z}
      SECTION = /\A(macros?|rules?|options?|inner|start)\s*(?:#.*)?\z/

      # Only literal values may be copied into an emitted pair. Double quotes
      # allow escapes, but interpolation belongs exclusively to regexp macros.
      STRING = /"(?:\\.|[^"\\#]|#(?![{@$]))*"|'(?:\\.|[^'\\])*'/
      SYMBOL = %r{:(?:#{STRING}|[[:alpha:]_][[:alnum:]_]*[!?=]?|[-+*/%&|^!~<>])}
      NUMBER = /[+-]?(?:0[xX]\h+|0[bB][01]+|0[oO]?[0-7]+|(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)/
      KIND = /#{SYMBOL}|#{STRING}|text/
      VALUE = /#{KIND}|#{NUMBER}|true|false|nil|text\.(?:to_i|to_f|to_sym)(?:\(\s*\))?/
      PAIR = /\A\[\s*(#{KIND})\s*,\s*(#{VALUE})\s*,?\s*\]\z/
      TRANSITION = /:([A-Za-z_]\w*)|nil/
      STATE_PAIR = /\A\[\s*:state\s*,\s*(#{TRANSITION})\s*,?\s*\]\z/
      BLOCK = /\A(?:\{(.*?)\}|do\b(.*?)\bend)\s*(?:#.*)?\z/

      def self.regexp(literal, macros)
        match = REGEXP.match(literal)
        raise ArgumentError, "invalid regexp. Check its delimiters and escapes" unless match && !match[3]

        # Consume an escape as one unit so an escaped hash stays literal.
        pattern = match[1][1...-1].gsub(/\\.|#\{\s*([A-Z]\w*)\s*\}|#[{@$]/m) do |token|
          if (name = ::Regexp.last_match(1))
            macros.fetch(name) { raise ArgumentError, "undefined regexp macro #{name}. Declare it before use" }.to_s
          elsif token.start_with?("#")
            raise ArgumentError, "unsupported regexp interpolation. Reference only declared regexp macros"
          else
            token == '\/' ? "/" : token
          end
        end
        ::Regexp.new(pattern, match[2].delete("o"))
      end

      def initialize(path, source)
        @path = path
        @source = source.force_encoding(Encoding::UTF_8)
        @macros = {}
        @rules = []
        @states = {}
        @targets = {}
        @warnings = []
      end

      def run
        if @source.valid_encoding?
          @source.each_line.with_index(1) { |line, number| read_line(line.strip, number) }
          warn_at(1, "add a lexer class declaration") unless @class_name
          warn_at(1, "close the specification with end") unless @closed
          warn_at(1, "add an importable rule to the rule section") if @rules.empty? && @warnings.empty?
          @targets.except(*@states.keys).each { |name, number| warn_at(number, "state #{name} has no rules. Add a rule for it") }
        else
          warn_at(1, "convert the source to UTF-8 before importing")
        end

        complete = @warnings.empty?
        Result.new(source: complete ? render : nil, warnings: @warnings.freeze, complete?: complete)
      end

      private

      def read_line(line, number)
        if line.start_with?("#")
          coding = line[/\b(?:en)?coding:\s*([\w-]+)/i, 1] if number <= 2
          warn_at(number, "convert the source to UTF-8 and update the encoding comment") if coding && coding.upcase != "UTF-8"
          return
        end
        return if line.empty?
        return read_class(line, number) unless @class_name
        return warn_at(number, "move Ruby footer code to a separate file") if @closed

        if line.match?(/\Aend\s*(?:#.*)?\z/)
          @closed = true
        elsif (heading = SECTION.match(line))
          @section = heading[1].delete_suffix("s")
        elsif @section == "macro"
          read_macro(line, number)
        elsif @section == "rule"
          read_rule(line, number)
        elsif @section == "option"
          warn_at(number, "unsupported option #{line.split.first.inspect}. Reproduce its behavior in the lexer or parser wrapper")
        elsif @section
          warn_at(number, "unsupported #{@section} code. Move it to the lexer or parser wrapper")
        else
          warn_at(number, "unexpected section content. Use a macro or rule section")
        end
      end

      def read_class(line, number)
        header = line.match(/\Aclass\s+([A-Z][A-Za-z0-9_]*)\s*([^#]*)(?:#.*)?\z/)
        return warn_at(number, "unsupported Ruby header. Move it to a separate file before the lexer class") unless header

        @class_name = header[1]
        return if header[2].strip.empty?

        warn_at(number, "unsupported superclass or qualified class. Adapt the parser to a separate Flexr lexer")
      end

      def read_macro(line, number)
        name, literal = line.split(/\s+/, 2)
        return warn_at(number, "define a macro as CONSTANT /regexp/") unless name.match?(/\A[A-Z][A-Za-z0-9_]*\z/) && literal
        return warn_at(number, "duplicate macro #{name}. Keep one definition before its uses") if @macros.key?(name)

        regexp, tail = parse_regexp(literal, number)
        return unless regexp
        return warn_at(number, "unexpected text after macro regexp. Remove it or use a comment") unless blank_or_comment?(tail)

        @macros[name] = regexp
      end

      def read_rule(line, number)
        case line
        when /\A:\s/, /\A\|/
          return warn_at(number, "unsupported guard group. Preserve the group guard when rewriting its rules")
        when /\A:([A-Za-z_]\w*)\s+(.*)/
          state = ::Regexp.last_match(1)
          line = ::Regexp.last_match(2)
          return warn_at(number, "rename state #{state}. Flexr reserves this name") if state.casecmp?("initial")

          @states[state] = !state.match?(/\A[A-Z]/)
        when /\A\w+[?!]?\s/
          return warn_at(number, "unsupported rule predicate. Move the predicate into explicit lexer state or parser logic")
        end

        regexp, action = parse_regexp(line, number)
        return unless regexp

        emission = translate_action(action, number)
        return unless emission

        # An empty match repeats forever unless it changes the state.
        regexp = ::Regexp.new(regexp.source.sub(REPEATED, '\1+'), regexp.options) unless emission.start_with?("begin_state")
        return unless supported_rule_regexp?(regexp, number)

        pattern = regexp.casefold? ? regexp.to_s : regexp.source
        @rules << [state, "#{"<#{state}>" if state}#{Importer.rule_pattern(pattern)}  #{emission}"]
      end

      def parse_regexp(line, number)
        match = REGEXP.match(line)
        return warn_at(number, "expected a slash-delimited regexp followed by an optional action") unless match
        return warn_at(number, "unsupported regexp flag #{match[2].inspect}. Use no flag, /i, or /o") unless %w[i o].include?(match[2]) || match[2].empty?

        [self.class.regexp(match[1] + match[2], @macros), match[3].to_s]
      rescue ArgumentError, RegexpError => e
        warn_at(number, "cannot import regexp: #{e.message}")
      end

      def supported_rule_regexp?(regexp, number)
        return warn_at(number, "rewrite Unicode property or POSIX class patterns before importing because Ruby and flexr may use different Unicode tables") if Regexp::Matcher.reference?(regexp, encoding: Encoding::UTF_8)

        ast = Regexp::Parser.new(regexp.source, options: regexp.options).parse
        return warn_at(number, "rewrite regexp lookbehind as separate rules or states before importing") if Regexp::AST.lookbehind?(ast)
        return warn_at(number, "rewrite regexp anchors against the input position before importing") if anchor?(ast)
        return warn_at(number, "rewrite the regexp to consume input because it can match an empty string") if Regexp::AST.nullable?(ast)
        return warn_at(number, "rewrite absence groups before using the firstmatch backend") if Regexp::AST.absence?(ast)
        return warn_at(number, "rewrite lazy quantifiers before using the firstmatch backend") if Regexp::AST.lazy_lowering(ast)

        true
      rescue CompileError => e
        help = e.diagnostic&.help
        warn_at(number, help ? "#{e.message} (#{help})" : e.message)
      end

      def anchor?(node)
        return %i[bol line_start source_start].include?(node.kind) if node.is_a?(Regexp::AST::Anchor)
        return true if node.is_a?(Regexp::AST::WordBoundary)
        return anchor?(node.child) if node.respond_to?(:child)

        node.respond_to?(:children) && node.children.any? { |child| anchor?(child) }
      end

      def translate_action(action, number)
        return :skip if blank_or_comment?(action)
        return translate_transition(::Regexp.last_match(1), number) if action.match(/\A(#{TRANSITION})\s*(?:#.*)?\z/)

        block = BLOCK.match(action)
        if block
          body = (block[1] || block[2]).strip.delete_suffix(";").rstrip
          return :skip if body.empty? || %w[nil next].include?(body)

          return translate_transition(::Regexp.last_match(1), number) if body.match(STATE_PAIR)

          pair = PAIR.match(body)
          return "emit(#{pair[1]}, #{pair[2]})" if pair && !state_symbol?(pair[1])
        end
        warn_at(number, "unsupported Ruby action. Translate it manually to emit(token, value) or skip")
      end

      # oedipus_lex returns each transition to the parser as a :state token.
      def translate_transition(target, number)
        name = target.delete_prefix(":") unless target == "nil"
        @targets[name] ||= number if name
        "begin_state :#{name || 'initial'}; emit(:state, #{target})"
      end

      def state_symbol?(kind)
        # Only a literal target can be translated. Reject ambiguous escapes.
        kind.start_with?(":") && (kind.include?("\\") || %w[:state :"state" :'state'].include?(kind))
      end

      def blank_or_comment?(text)
        text.empty? || text.start_with?("#")
      end

      def warn_at(number, message)
        @warnings << "#{@path}:#{number}: #{message}"
        nil
      end

      def render
        declarations = @states.map { |name, inclusive| "#{inclusive ? '%s' : '%x'} #{name}" }
        # oedipus_lex tries the rules without a state first, then those of each state.
        order = [nil, *@states.keys]
        rules = order.flat_map { |state| @rules.filter_map { |name, rule| rule if name == state } }
        ["%backend firstmatch", *declarations, "%%", *rules, "%%", "class #{@class_name} < Flexr::Lexer", "end", ""].join("\n")
      end
    end
  end
end
