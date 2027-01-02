# frozen_string_literal: true

require "strscan"
require_relative "action_effects"

module Flexr
  module Source
    RuleDefinition = Struct.new(
      :index, :patterns, :trailing, :action_source, :action, :states, :bol_only, :end_anchor,
      :pattern_conditions, :bind_action, :reads_locals, :channel, :priority, :emits,
      :span, :action_steps, :after_token, :not_after_token, :rejects, keyword_init: true
    )
    SpecSource = Struct.new(
      :source, :path, :class_name, :declarations, :rules, :config, :rule_file, :first_dsl_offset,
      :states, :flexr_require_spans, :dsl_edits, :uses_input_stack, :uses_delegation,
      :uses_dynamic_delimiters, :uses_reject, :reject_states, :capability_locations, :declarative_require_span,
      :data_bytesize, :superclass_span, :eof_action_sources, keyword_init: true
    )

    class RuleFile
      Span = Data.define(:start, :finish, :origin, :origin_end)
      private_constant :Span

      NAME = /[A-Z][a-zA-Z0-9_]*/
      STATE = /[a-zA-Z_][a-zA-Z0-9_]*/
      DIRECTIVES = %w[%accel %backend %emits %encoding %indentation %keywords %option %shortest %token_kind].freeze
      QUOTED = /"(?:\\.|[^"\\])*"/
      ESCAPES = { "n" => "\n", "r" => "\r", "t" => "\t", "f" => "\f", "v" => "\v", "a" => "\a", "b" => "\b", "e" => "\e" }.freeze
      ESCAPE = /\\(?:x(\h{1,2})|u(\h{4})|u\{\s*(\h+(?:\s+\h+)*)\s*\}|(0[0-7]{0,2})|(.))/mn

      BYTE_ORDER_MARK = "\uFEFF"
      private_constant :BYTE_ORDER_MARK

      HEADER = "# frozen_string_literal: true\nrequire \"flexr\"\n"
      SUPERCLASS = /^([ \t]*)class[ \t]+((?:::)?[A-Z]\w*(?:::[A-Z]\w*)*)[ \t]*<[ \t]*((?:::)?Flexr::Lexer)\b/

      BODY_SETTING = /(?:(rule|use|state|all_states|on_eof)|emits|keywords|indentation|backend|token_kind|encoding|option|accel)(?=[ \t(]+[^\s=.|&])/
      # Without its #, such a line is a rule that matches the empty string, so it is not a rule that someone turned off.
      COMMENT_RULE = /\A#(?:\.|\[\^(?:\\.|[^\]\\])+\])\*\S*[ \t]+\S/
      private_constant :BODY_SETTING, :COMMENT_RULE

      attr_reader :source, :directive_locations

      def initialize(source, path:)
        @source = source
        @path = path
        unless source.valid_encoding?
          first = source.each_char.take_while(&:valid_encoding?).sum(&:bytesize)
          message = "the file is not valid #{source.encoding}"
          raise CompileError.new("#{path}: #{message}", diagnostic: Diagnostics.error("FLEXR-E010", message, location: [first, first + 1],
                                                                                      help: "save the file as UTF-8; write a byte as \\xHH"))
        end
        text = source.delete_prefix(BYTE_ORDER_MARK)
        @lines = text.gsub(/\r\n?/, "\n").lines
        @line = 0
        @offsets = [source.bytesize - text.bytesize]
        @spans = []
        @state_lines = {}
        @ruby = +""
        @patterns = {}
        @constants = []
        @states = { initial: { inclusive: true } }
        @rows = []
        @scopes = []
        @shared = []
        @config = { backend: :table, token_kind: :array, encoding: Encoding::UTF_8, declared_tokens: [], options: {}, eof_rules: {} }
        @rules = []
        @directives = []
        @directive_locations = {}
        @edits = []
        @eof = {}
        @eof_lines = {}
        @comments = []
        @capabilities = {}
      end

      def read
        section do |line|
          first = @line
          while continued?(line)
            fail_at("unfinished definition") if @lines.empty? || @lines.first.strip == "%%"
            line = line.chop + next_line.lstrip
          end
          define(line, first)
        rescue ArgumentError => e
          fail_at(e.message, first)
        rescue CompileError => e
          e.diagnostic.location ||= [file_offset(@offsets[first - 1]), file_offset(@offsets[@line] - 1)] if e.diagnostic
          raise
        end
        if @caseless && (keywords = @directives.find { |_, _, entry| entry })
          fail_at("%keywords matches exact spellings; with %option caseless, write rules such as \"if\"  emit :IF", keywords.first)
        end
        section { |line| rule(line) }
        fail_at("expected } to close the state block", @scopes.last.last) unless @scopes.empty?
        fail_at("expected a rule after |", @shared.last[1]) unless @shared.empty?
        inject_rules(@lines.join)
      end

      def to_ruby
        read.source
      end

      def simple_nesting?
        @simple_nesting
      end

      def overrides
        @ruby.b.enum_for(:scan, /\bdef\s+(self\.)?([a-zA-Z_]\w*[!?=]?)/).filter_map do
          match = ::Regexp.last_match
          name = match[2].to_sym
          next unless match[1] ? Lexer.respond_to?(name, true) : Lexer.method_defined?(name) || Lexer.private_method_defined?(name)

          [name, match.offset(2)]
        end
      end

      def body = @ruby.byteslice(@body.first..)

      # A generated lexer runs the class body after it loads its tables, too late for rules and settings.
      # Warns instead of failing: Ruby text cannot show whether the class replaces such a method.
      def body_diagnostics
        start, indent = @body
        body = self.body.b
        body = body[/\A.*?(?=^#{indent}end\b)/m] || body
        return [] unless (depth = body[/^[ \t]+(?=\S)/])

        body.enum_for(:scan, /^#{depth}(#{BODY_SETTING})/n).filter_map do
          name, rule = ::Regexp.last_match.captures
          first = start + ::Regexp.last_match.begin(1)
          next if body.match?(/\bdef\s+self\.#{name}\b/)

          Diagnostics.warning("FLEXR-W029", "#{name} in the class body fails when the generated lexer loads",
                              location: [first, first + name.bytesize],
                              help: rule ? "write the rules between the two %% lines" : "write %#{name} before the first %% line")
        end
      end

      def comment_diagnostics
        @comments.map do |line|
          Diagnostics.warning("FLEXR-W033", "a line that starts with # is a comment, not a rule", location: line_span(line),
                                                                                                 help: 'write \# or "#" to match the character')
        end
      end

      def variable_diagnostics
        return [] unless @ruby.match?(/@[a-z]/)

        require_relative "runtime_variables"
        RuntimeVariables.diagnostics(@ruby)
      end

      # Compiles the actions and the Ruby section without running them. Only CRuby can do this without a parser gem.
      def syntax_diagnostics
        return [] unless defined?(RubyVM::InstructionSequence)

        verbose = $VERBOSE
        $VERBOSE = nil
        RubyVM::InstructionSequence.compile(@ruby, @path.to_s, @path.to_s)
        []
      rescue SyntaxError => e
        line, message = (e.message.match(/^> *(\d+) \|.*\n +\| +\^~* (.+)$/) || e.message.match(/:(\d+): (.+)/)).captures
        lines = @ruby.b.lines
        index = [line.to_i, lines.length].min - 1
        first = lines.first(index).sum(&:bytesize)
        first += lines[index][/\A\s*/].bytesize unless lines[index].strip.empty?
        help = "upto(...) works only in the Ruby DSL; in a rule file write a block as \\/\\*(?~\\*\\/)\\*\\/" if lines[index].match?(/\bupto\(/)
        [Diagnostics.error("FLEXR-E039", "invalid Ruby: #{message}", location: [first, first + lines[index].strip.bytesize], help: help)]
      ensure
        $VERBOSE = verbose
      end

      # Copied Ruby keeps byte offsets; a generated rule points to its entire source line.
      def original_span(span)
        from, to = span
        first = @spans.bsearch { |s| s.finish > from } || @spans.last
        last = @spans.bsearch { |s| s.finish >= [to, from + 1].max } || @spans.last
        left = first.origin_end ? first.origin : first.origin + from - first.start
        right = last.origin_end || (last.origin + to - last.start)
        [left, [left, right].max].map { |offset| file_offset(offset) }
      end

      def original_diagnostic(diagnostic)
        # The generated Ruby has no place for a comment, so its location is already in the rule file.
        return diagnostic if diagnostic.code == "FLEXR-W033" || !(diagnostic.location in [Integer, Integer])

        diagnostic.dup.tap { |item| item.location = original_span(item.location) }
      end

      def original_diagnostics(diagnostics) = rule_diagnostics(diagnostics).map { |item| original_diagnostic(item) }

      # The Ruby source has a copy of a rule for each of its states, but a warning is about the rule.
      # Such a rule is unreachable only if every copy is.
      def rule_diagnostics(diagnostics)
        copies = @rules.map { |rule| original_span(rule.span) }.tally
        found = diagnostics.filter_map { |item| original_diagnostic(item).location if item.code == "FLEXR-W001" }.tally
        diagnostics.filter_map do |item|
          unreachable = item.code == "FLEXR-W001"
          location = original_diagnostic(item).location
          [[item.code, item.message, location, (item.note unless unreachable)], item] unless
            unreachable && found.fetch(location, 1) < copies.fetch(location, 1)
        end.uniq(&:first).map(&:last)
      end

      def original_error(error)
        diagnostic = error.diagnostic
        return error if error.byte_pos || !diagnostic || !diagnostic.location

        error.class.new(error.message, diagnostic: original_diagnostic(diagnostic)).tap do |mapped|
          mapped.set_backtrace(error.backtrace)
        end
      end

      private

      def file_offset(offset)
        # Count the discarded carriage returns preceding this normalized byte offset.
        @crlf_offsets ||= @source.b.enum_for(:scan, /\r\n/).each_with_index.map { |_, i| ::Regexp.last_match.begin(0) - i }
        offset + (@crlf_offsets.bsearch_index { |newline| newline >= offset } || @crlf_offsets.size)
      end

      def continued?(line)
        index = line.bytesize
        index -= 1 while index.positive? && line.getbyte(index - 1) == "\\".ord
        (line.bytesize - index).odd?
      end

      def next_line
        @line += 1
        line = @lines.shift
        @offsets << (@offsets.last + line.bytesize)
        line.chomp
      end

      def section
        until @lines.empty?
          text = next_line
          line = text.strip
          return if line == "%%"
          @indent = text[/\A[ \t]*/]
          @comments << @line if line.match?(COMMENT_RULE)
          yield line unless line.empty? || line.start_with?("#")
        end
        fail_at("expected %% section separator", help: "write %% before the rules, and %% and a class after them")
      end

      def define(line, first)
        name, body = line.split(/[ \t]+/, 2)
        fail_at("%{ is not supported", help: "write Ruby code after the second %% line, before the class") if name == "%{"
        fail_at("missing definition after #{name}") unless body
        if %w[%x %s].include?(name)
          body.split.each do |state|
            fail_at("invalid or duplicate state #{state}") unless /\A#{STATE}\z/.match?(state) && !@states.key?(state.to_sym)
            @state_lines[state.to_sym] = first
            @states[state.to_sym] = { inclusive: name == "%s" }
          end
        else
          return directive(name, body, first) if name.start_with?("%")

          fail_at("invalid definition name #{name}", help: "start the name with an uppercase letter; write rules after the %% line") unless
            /\A#{NAME}\z/.match?(name)
          fail_at("duplicate definition #{name}") if @patterns.key?(name)
          scanner = StringScanner.new(body)
          parts = pattern_parts(scanner)
          fail_at("unexpected text in definition #{name}") unless scanner.eos?
          pattern = regex_source(parts)
          @patterns[name] = pattern
          compile_pattern(pattern)
          @constants << [first, name, literal_alternatives(parts), pattern]
        end
      end

      def directive(name, body, line)
        fail_at("unknown directive #{name}", help: "supported: %s and %x for states, #{DIRECTIVES.join(', ')}") unless DIRECTIVES.include?(name)
        words = body.split
        value = words.first
        case name
        when "%emits"
          fail_at("invalid token name") unless words.all? { |word| /\A#{STATE}\z/.match?(word) }
          tokens = words.map(&:to_sym)
          @config[:declared_tokens].concat(tokens)
          row = "emits #{tokens.map(&:inspect).join(', ')}"
        when "%option"
          if body.start_with?("max_backreference_expansion:")
            limit = Integer(body.split(":", 2).last, exception: false)
            @config[:options][:max_backreference_expansion] = DSL::BackreferenceExpansion.validate!(limit)
            @directives << [line, "option max_backreference_expansion: #{limit}"]
            return
          end
          @caseless ||= words.include?("caseless")
          words -= ["caseless"]
          return if words.empty?

          options = words.map { |word| Configuration.option!(word.to_sym) }
          options.each { |option| @config[:options][option] = true }
          row = "option #{options.map(&:inspect).join(', ')}"
        when "%shortest"
          states = words.map(&:to_sym)
          fail_at("unknown shortest state") unless (states - @states.keys).empty?
          @config[:options][:shortest_states] = Array(@config[:options][:shortest_states]) | states
          return
        when "%keywords"
          fail_at("expected a base token for %keywords") unless /\A#{STATE}\z/.match?(value)
          scanner = StringScanner.new(body.delete_prefix(value))
          entries = []
          while scanner.skip(/\s+/) && scanner.scan(QUOTED)
            word = unquote(scanner.matched)
            type = scanner.scan(/\s*=>\s*:(#{STATE})/) ? scanner[1].to_sym : word.upcase.to_sym
            entries << [word, type]
          end
          fail_at("expected quoted keywords") unless scanner.eos? && !entries.empty?
          table = {}
          entries.each do |word, type|
            if table.key?(word) && table[word] != type
              Keywords.error!("keyword #{word.inspect} has conflicting types for #{value.to_sym.inspect}",
                              location: [file_offset(@offsets[line - 1]), file_offset(@offsets[line] - 1)])
            end
            table[word] = type
          end
          row = "keywords(#{table.inspect}, among: #{value.to_sym.inspect})"
          keyword_entry = [value.to_sym, table]
        when "%indentation"
          options = attributes(StringScanner.new(body))
          @config[:options][:indentation] = Runtime::Indentation.configuration(**options)
          row = "indentation **#{options.inspect}"
        else
          fail_at("expected one value for #{name}") unless words.one?
          case name
          when "%backend" then row = "backend #{(@config[:backend] = Configuration.backend!(value.to_sym)).inspect}"
          when "%accel" then row = "accel #{(@config[:options][:accel] = Configuration.accelerator!(value.to_sym)).inspect}"
          when "%token_kind" then row = "token_kind #{(@config[:token_kind] = Configuration.token_kind!(value.to_sym)).inspect}"
          when "%encoding"
            encoding = @config[:encoding] = Configuration.encoding!(value.tr("_", "-"))
            row = encoding == Encoding::BINARY ? "encoding Encoding::BINARY" : "encoding Encoding::UTF_8"
          end
        end
        @directives << [line, row, keyword_entry]
      end

      def attributes(scanner)
        result = {}
        loop do
          fail_at("expected an option name") unless scanner.scan(/(#{STATE}):\s*/)
          key = scanner[1].to_sym
          fail_at("duplicate option #{key}") if result.key?(key)
          result[key] = attribute_value(scanner)
          break unless scanner.skip(/\s*,\s*/)
        end
        fail_at("unexpected text after options") unless scanner.eos? || scanner.check(/\]/)
        result
      end

      # Escapes mean what they mean in a Ruby string. Bytes that a binary lexer names with \x come back as a binary string.
      def unquote(string)
        bytes = codepoints = false
        text = string[1...-1].b.gsub(ESCAPE) do
          byte, short, long, octal, char = ::Regexp.last_match.captures
          if byte || octal
            value = byte ? byte.hex : octal.oct
            bytes ||= value > 0x7f
            value.chr
          elsif short || long
            codepoints = true
            (short || long).split.map { |digits| codepoint(digits.hex) }.join
          else
            fail_at("invalid \\#{char} escape in a quoted literal") if %w[x u].include?(char)
            ESCAPES.fetch(char, char)
          end
        end
        return text if bytes && !codepoints && string.ascii_only? && @config[:encoding] == Encoding::BINARY

        text.force_encoding(Encoding::UTF_8)
        fail_at("quoted literal #{string} is not valid UTF-8") unless text.valid_encoding?
        text
      end

      def codepoint(value)
        fail_at("invalid Unicode codepoint in a quoted literal") if value > 0x10ffff || value.between?(0xd800, 0xdfff)
        [value].pack("U").b
      end

      def attribute_value(scanner)
        return nil if scanner.scan(/nil\b/)
        return scanner[1].to_sym if scanner.scan(/:(#{STATE})/)
        return scanner.matched.to_i if scanner.scan(/-?\d+/)
        return unquote(scanner.matched) if scanner.scan(QUOTED)
        fail_at("expected a symbol, number, string or list") unless scanner.skip(/\[\s*/)
        return [] if scanner.skip(/\]/)
        values = [attribute_value(scanner)]
        values << attribute_value(scanner) while scanner.skip(/\s*,\s*/)
        fail_at("unterminated option list") unless scanner.skip(/\s*\]/)
        values
      end

      def rule(line)
        return @scopes.pop if line == "}" && !@scopes.empty?

        scanner = StringScanner.new(line)
        states = @scopes.flat_map(&:first) | state_list(scanner)
        return @scopes << [states, @line] if line.start_with?("<") && scanner.rest == "{"

        first = @line
        if scanner.scan("<<EOF>>")
          states = [:initial] if states.empty?
          states.each do |state|
            fail_at("duplicate EOF action for #{state}") if @eof_lines.key?(state)
            @eof_lines[state] = @line
          end
        else
          states = active_states(states)
          pattern = pattern_value(scanner)
          trailing = pattern_value(scanner) if scanner.scan("/")
        end
        fail_at("expected a Ruby action after the pattern", help: ("end the rules with a %% line before the Ruby code" if line == "end")) unless
          scanner.skip(/[ \t]+/) && !scanner.eos?
        options = {}
        if pattern && scanner.skip(/\[(?=#{STATE}:)/)
          options = attributes(scanner)
          fail_at("expected ] and an action") unless scanner.skip(/\]\s+/) && !scanner.eos?
          unknown = options.keys - %i[priority channel emits after_token not_after_token]
          fail_at("unknown rule option #{unknown.first}") unless unknown.empty?
        end
        row = [states, first, pattern, trailing, options]
        @rows << row
        return @shared << row if scanner.rest == "|"

        code = action_code(scanner.rest)
        @shared.each { |shared| shared << code }
        @shared.clear
        row << code
      end

      def state_list(scanner)
        return [] unless scanner.scan(/<(\*|#{STATE}(?:\s*,\s*#{STATE})*)>/)
        return @states.keys if scanner[1] == "*"

        scanner[1].split(/\s*,\s*/).map(&:to_sym).each do |state|
          fail_at("unknown state #{state}", help: ActionEffects.state_help(state, @states.keys, "<%s>")) unless
            @states.key?(state)
        end
      end

      # Inclusive states already use the rules of the initial state.
      def active_states(states)
        return [:initial] if states.empty?
        return states unless states.include?(:initial)

        states.reject { |state| state != :initial && @states[state][:inclusive] }
      end

      # A block ends at a closing brace with the indentation of its rule, so its Ruby needs no parsing.
      def action_code(code)
        return code unless code.start_with?("{")

        if code == "{"
          first = @line
          body = +""
          loop do
            fail_at("expected } at the indentation of the rule to close its action", first) if @lines.empty?
            line = next_line
            break if line.rstrip == "#{@indent}}"
            body << line << "\n"
          end
          code = body.strip.include?("\n") ? "\n#{body.chomp}" : body.strip
        else
          fail_at("expected } at the end of the line, or a line break after {") unless code.end_with?("}")
          code = code[1...-1].strip
        end
        code.empty? ? "skip" : code
      end

      def pattern_value(scanner)
        parts = pattern_parts(scanner)
        return parts.first.last if !@caseless && parts.one? && parts.first.first == :literal

        compile_pattern(regex_source(parts))
      end

      def compile_pattern(source)
        fold = @caseless ? ::Regexp::IGNORECASE : 0
        flags = @config[:encoding] == Encoding::BINARY ? ::Regexp::NOENCODING : 0
        begin
          ::Regexp.new(source, flags | fold)
        rescue RegexpError => e
          return Pattern.build(regexp: @caseless ? "(?i:#{source})" : source) if e.message.include?("invalid pattern in look-behind")
          fail_at(e.message) unless flags.zero? && e.message.include?("multibyte")
          flags = ::Regexp::NOENCODING
          retry
        end
      end

      def pattern_parts(scanner)
        parts = []
        until scanner.eos? || scanner.check(%r{[ \t/]})
          if (quoted = scanner.scan(QUOTED))
            literal = unquote(quoted)
            parts << (literal.encoding == Encoding::BINARY ? [:regex, byte_source(literal)] : [:literal, literal])
          elsif scanner.peek(1) == '"'
            fail_at("unterminated quoted literal")
          elsif scanner.scan("[")
            parts << [:regex, character_class(scanner)]
          elsif scanner.scan(/\{(#{NAME})\}/)
            name = scanner[1]
            parts << [:regex, "(?:#{@patterns.fetch(name) { undefined_name(name) }})"]
          elsif scanner.scan("|")
            parts << [:or, "|"]
          else
            parts << [:regex, scanner.scan(/\\[pPu]\{[^}]*\}|\\.|[^"\\\[{|\/ \t]+/) || scanner.getch]
          end
        end
        if parts.empty?
          help = scanner.check("//") ? "start a comment with #" : "write the pattern without slashes, and a slash as \\/" if scanner.check("/")
          fail_at("expected a pattern", help: help)
        end
        parts
      end

      def character_class(scanner)
        start = scanner.pos - 1
        depth = 1
        scanner.skip(/\^?\]?/)
        until scanner.eos?
          next if scanner.scan(/\\.|[^\\\[\]]+/)
          case scanner.getch
          when "[" then depth += 1
          when "]" then depth -= 1
          end
          return scanner.string.byteslice(start...scanner.pos) if depth.zero?
        end
        fail_at("unterminated character class")
      end

      def literal_alternatives(parts)
        return unless parts.size > 1 && parts.size.odd?
        return unless parts.each_with_index.all? { |(kind, _), i| kind == (i.even? ? :literal : :or) }
        parts.filter_map { |kind, text| text if kind == :literal }
      end

      # Ruby reads a binary string in a generated file as UTF-8, so bytes become a regexp.
      def byte_source(literal)
        literal.each_char.map { |char| char.ascii_only? ? ::Regexp.escape(char) : format('\\x%02X', char.ord) }.join.encode(Encoding::UTF_8)
      end

      def regex_source(parts)
        parts.map { |kind, text| kind == :literal ? ::Regexp.escape(text) : text }.join
      end

      def pattern_ruby(pattern)
        case pattern
        when String then pattern.dump
        when Pattern then "pattern(regexp: #{pattern.operands.first.dump})"
        else "::Regexp.new(#{pattern.source.dump}, #{pattern.options})"
        end
      end

      def inject_rules(footer)
        # The class header marks the insertion point. The body stays verbatim.
        header = SUPERCLASS.match(footer)
        fail_at("expected one class inheriting from Flexr::Lexer in the Ruby section", @line + 1, help: "write one class, such as class Lexer < Flexr::Lexer, after the second %% line") unless
          header && !SUPERCLASS.match?(footer, header.end(0))
        prefix = footer[0...header.end(0)]
        suffix = footer[header.end(0)..]
        declarations = []
        @simple_nesting = true
        header.pre_match.lines.reverse_each do |line|
          next if line.strip.empty? || line.lstrip.start_with?("#")

          match = /\A(class|module)\s+([A-Z]\w*(?:::[A-Z]\w*)*)\s*(?:#.*)?\z/.match(line.strip)
          unless match
            @simple_nesting = false
            break
          end
          declarations.unshift(match.captures)
        end
        declarations.clear if header[2].start_with?("::")
        declarations << ["class", header[2]]
        build_source(header, prefix, suffix, declarations)
      end

      def build_source(header, prefix, suffix, declarations)
        append(HEADER, 0, 0)
        append(prefix, @offsets.last)
        offset = @ruby.bytesize
        superclass_span = [offset - header[3].bytesize, offset]
        @states[:initial][:location] = [offset - header[0].bytesize, offset]
        append("\n", @offsets.last + prefix.bytesize, @offsets.last + prefix.bytesize)
        indent = "#{header[1]}  "
        @constants.each do |line, name, literals, pattern|
          value = literals && !@caseless ? "#{literals.inspect}.freeze" : pattern_ruby(compile_pattern(pattern))
          append_line("#{name} = #{value}", indent, line)
        end
        insertion = @ruby.bytesize + indent.bytesize
        @directives.each do |line, row, keyword_entry|
          span = append_line(row, indent, line)
          @edits << [*span, ""]
          key = row[/\A\w+/].to_sym
          @directive_locations[key] = span
          row.scan(/:(\w+)/) { |word| @directive_locations[word.first.to_sym] = span } if key == :option
          if key == :keywords
            (@capabilities[:keywords] ||= []) << span
            base, table = keyword_entry
            Keywords.add!(@config[:options], @config[:declared_tokens], table, among: base, location: span)
          end
          @capabilities[:indentation] = [span] if row.start_with?("indentation ")
        end
        @states.each do |state, attributes|
          shortest = @config[:options][:shortest_states]&.include?(state)
          next if state == :initial && !shortest

          match = shortest ? ", match: :shortest" : ""
          span = append_line("state #{state.inspect}, inclusive: #{attributes[:inclusive]}#{match} do; end", indent, @state_lines.fetch(state, 1))
          attributes[:location] = span
          @edits << [*span, ""]
        end
        @rows.flat_map { |states, *row| states.map { |state| [state, *row] } }.each do |state, line, *row|
          if state != :initial
            span = append_line("state #{state.inspect}, inclusive: #{@states[state][:inclusive]} do", indent, line)
            @edits << [*span, ""]
          end
          emit_rule(state, state == :initial ? indent : "#{indent}  ", line, *row)
          @edits << [*append_line("end", indent, line), ""] unless state == :initial
        end
        @body = [@ruby.bytesize, header[1]]
        append(suffix, @offsets.last + prefix.bytesize)
        loader = [HEADER.index("require"), HEADER.bytesize - 1]
        # Only the lines before other code: a later line can be text in a heredoc.
        requires = prefix.b[/\A(?:[ \t]*(?:#.*|require\b.*)?\n)*/]
        loaders = [loader] + requires.enum_for(:scan, /^[ \t]*require[ \t(]+(["'])flexr\1\)?(?=[ \t]*(?:#.*)?$)/).map do
          ::Regexp.last_match.offset(0).map { |position| HEADER.bytesize + position }
        end
        data_start = Source.data_offset(@ruby)
        rejecting = @rules.select(&:rejects).flat_map(&:states).uniq
        rejecting |= @states.select { |_, info| info[:inclusive] }.keys if rejecting.include?(:initial)
        rejecting = @states.keys if @config[:options][:reject] || suffix.include?("reject!") || @eof.values.any? { |code, _| code.include?("reject!") }
        # An action whose effect is known calls none of these methods, even when its value contains their names.
        actions = @rules.select(&:action_source).reject { |rule| ActionEffects.value_steps(rule) }.map(&:action_source)
        code = [prefix, suffix, *actions, *@eof.values.map(&:first)].join("\n")
        SpecSource.new(source: @ruby, path: @path, rule_file: self, declarations: declarations,
          class_name: declarations.map(&:last).join("::"), rules: @rules, config: @config, states: @states,
          first_dsl_offset: @edits.empty? ? offset + 1 : insertion, dsl_edits: @edits,
          superclass_span: superclass_span, flexr_require_spans: loaders, data_bytesize: @ruby.bytesize - data_start,
          declarative_require_span: (loader if suffix.lines.all? { |line| ["", "end"].include?(line.strip) }),
          eof_action_sources: @eof, capability_locations: @capabilities,
          uses_input_stack: code.match?(/\bpush_input\b/), uses_delegation: code.match?(/\bdelegate\b/),
          uses_dynamic_delimiters: code.match?(/\bscan_until(?:_line)?\b/), uses_reject: !rejecting.empty?,
          reject_states: (rejecting unless rejecting.empty?))
      rescue CompileError => e
        raise original_error(e)
      end

      def simple_emit(code)
        match = /\Aemit\s+:(#{STATE}|#{QUOTED})\z/.match(code)
        return unless match

        name = match[1]
        return name.to_sym unless name.start_with?('"')
        return if name.match?(/\\(?![nrt"\\])/)
        return if name.include?('#{') || name.include?('#@') || name.include?('#$')

        unquote(name).to_sym
      end

      def emit_rule(state, indent, line, pattern, trailing, options, code)
        block = "{ #{code}\n}"
        action = "proc#{block}"
        unless pattern
          span = append_line("on_eof #{block}", indent, line)
          @eof[state] = [action, span]
          @config[:eof_rules][state] = "proc { instance_exec(&self.class.__flexr_generated_eof_actions.fetch(#{state.inspect})) }"
          @edits << [*span, "__flexr_bind_generated_eof(#{state.inspect}, #{action})"]
          (@capabilities[:eof_actions] ||= []) << span
          return
        end
        index = @rules.length
        arguments = [pattern_ruby(pattern)]
        arguments << "followed_by: #{pattern_ruby(trailing)}" if trailing
        arguments.concat(options.map { |key, value| "#{key}: #{value.inspect}" })
        if code == "skip" || options[:channel] == :skip
          arguments << "skip: true"
          action = :skip
        elsif !options[:emits] && (type = simple_emit(code))
          action = [:emit, type]
          arguments << "emit: #{action.last.inspect}"
        end
        bind = action.is_a?(String)
        row = "rule(#{arguments.join(', ')})"
        row << " #{block}" if bind
        span = append_line(row, indent, line)
        @edits << [*span, bind ? "__flexr_bind_generated_action(#{index}, #{action})" : ""]
        channel = Configuration.rule_channel!(options.fetch(:channel, :default))
        after, before = %i[after_token not_after_token].map do |name|
          Runtime::TokenFilters.types!(options[name], name, location: span) if options[name]
        end
        Runtime::TokenFilters.exclusive!(after, before, location: span)
        @rules << RuleDefinition.new(index: index, patterns: [pattern], trailing: trailing,
          action: action, action_source: (block if bind), bind_action: bind, states: [state], span: span,
          priority: Configuration.rule_priority!(options.fetch(:priority, 0)), channel: (channel unless %i[default skip].include?(channel)),
          emits: Configuration.rule_emits!(options[:emits], location: span), after_token: after, not_after_token: before,
          action_steps: (ActionEffects.steps(code) if bind), bol_only: false, rejects: bind && code.include?("reject!") && !ActionEffects.steps(code, values: true))
      rescue CompileError => e
        e.diagnostic.location ||= span if e.diagnostic
        raise
      end

      def append_line(row, indent, line)
        start = @ruby.bytesize + indent.bytesize
        append("#{indent}#{row}\n", @offsets[line - 1], @offsets[line] - 1)
        [start, @ruby.bytesize - 1]
      end

      def append(text, origin, origin_end = nil)
        start = @ruby.bytesize
        @ruby << text
        @spans << Span.new(start, @ruby.bytesize, origin, origin_end) unless text.empty?
      end

      def undefined_name(name)
        fail_at("unknown definition #{name}", help: ActionEffects.similar_help(name, @patterns.keys, "{%s}") || "define #{name} before the first %% line")
      end

      def fail_at(message, line = @line, help: nil)
        raise CompileError.new("#{@path}:#{line}: #{message}", diagnostic: Diagnostics.error("FLEXR-E010", message, location: line_span(line), help: help))
      end

      def line_span(line)
        first = @offsets.fetch(line - 1, @offsets.last)
        last = @offsets.fetch(line, first + 1) - 1
        [file_offset(first), file_offset([first, last].max)]
      end
    end
  end
end
