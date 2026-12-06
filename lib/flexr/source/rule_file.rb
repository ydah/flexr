# frozen_string_literal: true

require "strscan"

module Flexr
  module Source
    class RuleFile
      Span = Data.define(:start, :finish, :origin, :origin_end)
      private_constant :Span

      NAME = /[A-Z][a-zA-Z0-9_]*/
      STATE = /[a-zA-Z_][a-zA-Z0-9_]*/
      QUOTED = /"(?:\\.|[^"\\])*"/
      ESCAPES = { "n" => "\n", "r" => "\r", "t" => "\t" }.freeze

      attr_reader :source

      def initialize(source, path:)
        @source = source
        @lines = source.gsub(/\r\n?/, "\n").lines
        @path = path
        @line = 0
        @offsets = [0]
        @spans = []
        @state_lines = {}
        @ruby = +""
        @patterns = {}
        @constants = []
        @states = { nil => [] }
      end

      def to_ruby
        require "prism"
        section do |line|
          first = @line
          while continued?(line)
            fail_at("unfinished definition") if @lines.empty? || @lines.first.strip == "%%"
            line = line.chop + next_line.lstrip
          end
          define(line, first)
        end
        section { |line| rule(line) }
        inject_rules(@lines.join)
      rescue LoadError => e
        raise unless e.path == "prism"
        raise CompileError, "Prism is required for rule files. Install it with gem install prism"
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
        return diagnostic unless diagnostic.location in [Integer, Integer]

        diagnostic.dup.tap { |item| item.location = original_span(item.location) }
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
          line = next_line.strip
          return if line == "%%"
          yield line unless line.empty? || line.start_with?("#")
        end
        fail_at("expected %% section separator")
      end

      def define(line, first)
        name, body = line.split(/[ \t]+/, 2)
        fail_at("missing definition after #{name}") unless body
        if name == "%x"
          body.split.each do |state|
            fail_at("invalid or duplicate state #{state}") unless /\A#{STATE}\z/.match?(state) && !@states.key?(state) && state != "initial"
            @state_lines[state] = first
            @states[state] = []
          end
        else
          fail_at("invalid or duplicate definition #{name}") unless /\A#{NAME}\z/.match?(name) && !@patterns.key?(name)
          scanner = StringScanner.new(body)
          parts = pattern_parts(scanner)
          fail_at("unexpected text in definition #{name}") unless scanner.eos?
          pattern = regex_source(parts)
          @patterns[name] = pattern
          literals = literal_alternatives(parts)
          value = literals ? "#{literals.inspect}.freeze" : regex_ruby(pattern)
          @constants << [first, "#{name} = #{value}"]
        end
      end

      def rule(line)
        scanner = StringScanner.new(line)
        state = scanner[1] if scanner.scan(/<(#{STATE})>/)
        fail_at("unknown state #{state}") unless @states.key?(state)
        if scanner.scan("<<EOF>>")
          @states.fetch(state) << [@line, "on_eof { #{action(scanner)}\n}"]
          return
        end

        pattern = regex_ruby(regex_source(pattern_parts(scanner)))
        if scanner.scan("/")
          context = regex_ruby(regex_source(pattern_parts(scanner)))
          pattern = "#{pattern}, followed_by: #{context}"
        end
        ruby = action(scanner)
        row = ruby == "skip" ? "rule(#{pattern}, skip: true)" : "rule(#{pattern}) { #{ruby}\n}"
        @states.fetch(state) << [@line, row]
      end

      def action(scanner)
        fail_at("expected a Ruby action after the pattern") unless scanner.skip(/[ \t]+/) && !scanner.eos?
        ruby = scanner.rest
        parsed = ::Prism.parse("proc { #{ruby}\n}")
        fail_at(parsed.errors.first.message) unless parsed.success?
        ruby
      end

      def pattern_parts(scanner)
        parts = []
        until scanner.eos? || scanner.check(%r{[ \t/]})
          if (quoted = scanner.scan(QUOTED))
            literal = quoted[1...-1].gsub(/\\(.)/) { ESCAPES.fetch(::Regexp.last_match(1)) { ::Regexp.last_match(1) } }
            parts << [:literal, literal]
          elsif scanner.peek(1) == '"'
            fail_at("unterminated quoted literal")
          elsif scanner.scan("[")
            parts << [:regex, character_class(scanner)]
          elsif scanner.scan(/\{(#{NAME})\}/)
            name = scanner[1]
            parts << [:regex, "(?:#{@patterns.fetch(name) { fail_at("unknown definition #{name}") }})"]
          elsif scanner.scan("|")
            parts << [:or, "|"]
          else
            parts << [:regex, scanner.scan(/\\[pPu]\{[^}]*\}|\\.|[^"\\\[{|\/ \t]+/) || scanner.getch]
          end
        end
        fail_at("expected a pattern") if parts.empty?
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

      def regex_source(parts)
        pattern = parts.map { |kind, text| kind == :literal ? ::Regexp.escape(text) : text }.join
        ::Regexp.new(pattern)
        pattern
      rescue RegexpError => e
        fail_at(e.message)
      end

      def regex_ruby(pattern)
        "::Regexp.new(#{pattern.dump})"
      end

      def inject_rules(footer)
        parsed = ::Prism.parse(footer)
        unless parsed.success?
          error = parsed.errors.first
          fail_at(error.message, @line + error.location.start_line)
        end
        classes = []
        parsed.value.breadth_first_search do |node|
          classes << node if node.is_a?(::Prism::ClassNode) && node.superclass&.slice&.delete_prefix("::") == "Flexr::Lexer"
          false
        end
        fail_at("expected one class inheriting from Flexr::Lexer in the Ruby section", @line + 1) unless classes.one?

        klass = classes.first
        offset = klass.superclass.location.end_offset
        indent = " " * (klass.location.start_column + 2)
        append("# frozen_string_literal: true\nrequire \"flexr\"\n", 0, 0)
        append(footer.byteslice(0...offset), @offsets.last)
        append("\n", @offsets.last + offset, @offsets.last + offset)
        @constants.each { |line, row| append_line(row, indent, line) }
        @states.each do |state, rules|
          append_line("state :#{state} do", indent, @state_lines.fetch(state)) if state
          rules.each { |line, row| append_line(row, state ? "#{indent}  " : indent, line) }
          append_line("end", indent, @state_lines.fetch(state)) if state
        end
        append(footer.byteslice(offset..), @offsets.last + offset)
        @ruby
      end

      def append_line(row, indent, line)
        text = row.lines.map { |part| indent + part }.join << "\n"
        append(text, @offsets[line - 1], @offsets[line] - 1)
      end

      def append(text, origin, origin_end = nil)
        start = @ruby.bytesize
        @ruby << text
        @spans << Span.new(start, @ruby.bytesize, origin, origin_end) unless text.empty?
      end

      def fail_at(message, line = @line)
        raise CompileError, "#{@path}:#{line}: #{message}"
      end
    end
  end
end
