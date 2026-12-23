# frozen_string_literal: true

require_relative "runtime" unless defined?(Flexr::Lexer)

module Flexr
  class Importer
    Result = Struct.new(:source, :warnings, :complete?, keyword_init: true)

    class UnsupportedFormatError < CompileError; end

    # Flexr behaves this way already, or the option only tunes the generated C.
    IGNORED_FLEX_OPTIONS = %w[yylineno noyywrap nounput noinput noyy_top_state case-sensitive nocaseless
                              never-interactive batch 8bit warn nowarn noline nodefault stack
                              outfile prefix header-file].freeze
    CLASS = /\[\^?\]?(?:\[:\^?\w+:\]|\\.|[^\]\\])*\]/m
    REGEXP_ATOM = /\\.|#{CLASS}/m
    FLEX_ATOM = /\\(?:[0-7]{1,3}|x\h{1,2}|.)|"(?:\\.|[^"\\])*"|#{CLASS}/m
    FLEX_TOKEN = /#{FLEX_ATOM}|\{[^{}]*\}|\(\?[a-z-]*:|./m
    C_TOKEN = %r{"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|/\*.*?\*/|//[^\n]*}m
    C_EXPRESSION = /(?:'(?:\\.|[^'\\])*'|[^;'])+/
    LINE_COUNTER = /(?:\+\+\s*(\w*line\w*)|\b(\w*line\w*)\s*\+\+)\s*(?:;|\z)/i
    EMITTED_TYPE = /:\w+|'(?:\\['\\]|[^'\\])'|"\\\w"|text\[0\]/
    EMITTED_VALUE = /text(?:\.to_[if](?:\(\d+\))?)?|-?\d+/
    TRANSLATED_STATEMENT = /emit\ #{EMITTED_TYPE}(?:,\ (?:#{EMITTED_VALUE}))?|skip|echo|more|pop_state|
                            less\((?:text\.bytesize|[\d\s+-])+\)|(?:begin|push)_state\ :\w+/x
    TRANSLATED_ACTION = /\A\s*(?:(?:#{TRANSLATED_STATEMENT})?\s*(?:[;\n]\s*|\z))*\z/
    private_constant :IGNORED_FLEX_OPTIONS, :CLASS, :REGEXP_ATOM, :FLEX_ATOM, :FLEX_TOKEN, :C_TOKEN, :C_EXPRESSION,
                     :LINE_COUNTER, :EMITTED_TYPE, :EMITTED_VALUE, :TRANSLATED_STATEMENT, :TRANSLATED_ACTION

    def self.import(path, from: nil)
      return new(path, File.binread(path)).run unless from
      raise ArgumentError, "unsupported import format: #{from.inspect}" unless from == :oedipus_lex
      raise UnsupportedFormatError, "oedipus_lex import expects a .rex file" unless File.extname(path).downcase == ".rex"

      require_relative "importer/oedipus_lex"
      OedipusLex.new(path, File.binread(path)).run
    end

    # Quote rule-file delimiters without doubling existing regexp escapes.
    def self.rule_pattern(pattern)
      pattern.gsub(%r{\\.|["/ \t]}) { |part| part.start_with?("\\") ? part : "\\#{part}" }
        .sub(/\A[<#]/) { |char| "\\#{char}" }
    end

    def initialize(path, source)
      @path = path
      @source = source.force_encoding(Encoding::UTF_8)
      @warnings = []
      @complete = true
      @macros = {}
      @states = {}
      @rules = []
      @eof_rules = []
      @shared = []
      @flex = true
    end

    def run
      case File.extname(@path).downcase
      when ".l", ".lex"
        parse_flex
      when ".rex"
        parse_rexical
      else
        raise UnsupportedFormatError, "import expects a flex .l or rexical .rex file"
      end

      Result.new(source: render, warnings: @warnings.freeze, complete?: @complete)
    end

    private

    def parse_flex
      sections = @source.split(/^%%\s*$/)
      raise CompileError, "flex specification must contain a %% rule separator" if sections.length < 2

      declarations = sections.shift
      rules = sections.shift
      footer = sections.join("%%\n")
      parse_declarations(declarations)
      parse_rules(rules)
      add_comment_block(footer, "footer") unless footer.strip.empty?
    end

    def parse_rexical
      @flex = false
      @warnings << "Rexical uses first-match semantics; imported rules will use flexr longest-match semantics"
      @source.scan(/^\s*macro\s*\n(.*?)^\s*end\s*$/m) do |body|
        body.first.each_line do |line|
          name, expression = line.strip.split(/\s+/, 2)
          @macros[name] = expression if name && expression
        end
      end
      match = @source.match(/^\s*rule\s*\n(.*?)^\s*end\s*$/m)
      raise CompileError, "rexical specification has no rule section" unless match

      parse_rules(match[1].lines.map { |line| normalize_rexical_line(line) }.join)
      warn_rexical_semantic_differences
      header = @source.lines.take_while { |line| !line.match?(/^\s*(?:macro|rule)\b/) }.join
      add_comment_block(header, "rexical header") unless header.strip.empty?
    end

    def parse_declarations(text)
      text = text.gsub(%r{^%(?:top)?\{[^\n]*\n.*?^%?\}[^\n]*\n?|^\s*/\*.*?\*/}m) do |block|
        add_comment_block(block, "declaration")
        "\n"
      end
      text.each_line do |line|
        stripped = line.strip
        case stripped
        when "", /^%\{/
          next
        when /^%x\s+(.+)/
          ::Regexp.last_match(1).split.each { |name| @states[name] = false }
        when /^%s\s+(.+)/
          ::Regexp.last_match(1).split.each { |name| @states[name] = true }
        when /^%token\s+(.+)/
          @declared_tokens ||= []
          @declared_tokens.concat(::Regexp.last_match(1).split.map(&:to_sym))
        when /^%option\s+(.+)/
          parse_flex_options(::Regexp.last_match(1))
        when /^%[A-Za-z]/
          warn_incomplete("unsupported flex declaration: #{stripped}")
        when /^([A-Za-z_]\w*)\s+(.+)/
          @macros[::Regexp.last_match(1)] = ::Regexp.last_match(2).strip
        else
          add_comment_block(line, "declaration")
        end
      end
    end

    def parse_rules(text)
      lines = text.each_line.to_a
      index = 0
      pending_pattern = nil
      @scopes = []

      while index < lines.length
        line = lines[index]
        index += 1
        next if line.strip.empty?

        if line.match?(%r{\A\s*(?:/\*|%\{)})
          finish = line.lstrip.start_with?("%") ? /^\s*%\}/ : %r{\*/}
          warn_incomplete("C code between rules is not imported: #{line.strip}") if line.lstrip.start_with?("%")
          until line.match?(finish) || index >= lines.length
            line = lines[index]
            index += 1
          end
          next
        elsif @flex && @scopes.empty? && line.match?(/\A[ \t]/)
          warn_incomplete("C code between rules is not imported: #{line.strip}")
          next
        end

        if (scope = line.strip[/\A<[^<>]+>(?=\{\z)/])
          @scopes << extract_states(scope).first
          next
        elsif line.strip == "}" && @scopes.any?
          @scopes.pop
          next
        end

        pattern, action = split_rule_line(line)
        if pattern && action
          action, index = collect_action(action, lines, index)
        elsif pattern && @flex
          action = ";"
        elsif pattern
          pending_pattern = pattern
          next
        elsif pending_pattern
          action = line.strip
          action, index = collect_action(action, lines, index)
          pattern = pending_pattern
          pending_pattern = nil
        else
          warn_incomplete("could not parse flex rule: #{line.strip}")
          next
        end

        add_rule(pattern, action)
      end
      warn_incomplete("rule has no action: #{pending_pattern}") if pending_pattern
      return if @shared.empty?

      warn_incomplete("no rule follows an action of |")
      @shared.each { |shared| shared[:action] = "skip" }
    end

    def collect_action(action, lines, index)
      return [action, index] unless action.lstrip.start_with?("{")

      action = "#{action}\n"
      while brace_delta(action).positive? && index < lines.length
        action = "#{action}#{lines[index]}"
        index += 1
      end
      warn_incomplete("unterminated flex action") if brace_delta(action).positive?
      [action, index]
    end

    def add_rule(pattern, action)
      states, pattern = extract_states(pattern)
      rule = { states: (@scopes.flatten + states).uniq }
      if pattern == "<<EOF>>"
        @eof_rules << rule
      else
        expanded = expand_macros(pattern)
        translated = @flex ? normalize_pattern(expanded) : Importer.rule_pattern(expanded)
        rule.update(pattern: translated, raw_pattern: expanded)
        @rules << rule
      end
      @shared << rule
      return if action.strip == "|"

      translated, complete = translate_action(action, eof: @shared.all? { |shared| !shared.key?(:pattern) })
      @complete = false unless complete
      @shared.each { |shared| shared[:action] = translated }
      @shared.clear
    end

    def extract_states(pattern)
      match = pattern.match(/\A<([^<>]+)>/)
      return [[], pattern] unless match

      names = match[1].split(",").map(&:strip)
      names = ["INITIAL", *@states.keys] if names.include?("*")
      names = names.map { |name| name == "INITIAL" ? :initial : name.to_sym }
      [names, pattern.delete_prefix(match[0])]
    end

    def expand_macros(pattern)
      atom = @flex ? FLEX_ATOM : REGEXP_ATOM
      result = pattern
      10.times do
        before = result
        result = result.gsub(/#{atom}|\{([A-Za-z_][\w-]*)\}/m) do |part|
          expression = @macros[::Regexp.last_match(1)]
          next part unless expression

          @flex && expression.match?(/\A\^|\$\z/) ? expression : "(?:#{expression})"
        end
        break if before == result
      end
      warn_incomplete("unresolved flex macro in #{pattern}") if result.gsub(atom, "").match?(/\{[A-Za-z_][\w-]*\}/)
      result
    end

    def normalize_pattern(pattern)
      tokens = pattern.scan(FLEX_TOKEN)
      warn_incomplete("unterminated quoted flex pattern: #{pattern}") if tokens.include?('"')
      # In flex, $ needs a newline after the match and does not accept the end of input.
      tokens = [*tokens[0...-1], "/", "\\n"] if tokens.last == "$"
      anchored = tokens.first == "^"
      tokens = tokens.drop(1) if anchored
      slash = tokens.index("/") || tokens.length
      head = flex_regexp(tokens[0...slash])
      head = "(?:#{head})" if anchored && tokens[0...slash].include?("|")
      body = "#{'^' if anchored}#{Importer.rule_pattern(head)}"
      slash < tokens.length ? "#{body}/#{Importer.rule_pattern(flex_regexp(tokens.drop(slash + 1)))}" : body
    end

    def flex_regexp(tokens)
      parts = []
      tokens.each_with_index do |token, index|
        parts << case token
        when /\A"./m
          literal = token[1...-1].gsub(/\\(?:[0-7]{1,3}|x\h{1,2}|.)/m) { |escape| flex_escape(escape) }
          escaped = ::Regexp.escape(literal)
          literal.length != 1 && tokens[index + 1]&.match?(/\A(?:[*+?]|\{\d)/) ? "(?:#{escaped})" : escaped
        when /\A\[./m
          operator = tokens[index - 1] if index.positive?
          next parts << flex_class(token) unless ["{-}", "{+}"].include?(operator)

          left = parts.pop
          operator == "{+}" ? "[#{left}#{flex_class(token)}]" : "[#{left}&&[^#{flex_class(token)}]]"
        when "{-}", "{+}" then next
        when /\A\\/ then ::Regexp.escape(flex_escape(token))
        when /\A\(\?/ then token.tr("s", "m")
        when "^", "$" then "\\#{token}"
        else token
        end
      end
      parts.join
    end

    def flex_class(token)
      negated = token.start_with?("[^")
      body = token[(negated ? 2 : 1)...-1].gsub(/\[:\^?\w+:\]|\\(?:[0-7]{1,3}|x\h{1,2}|.)|[\[\]&]/m) do |part|
        next part if part.start_with?("[:")

        character = part.start_with?("\\") ? flex_escape(part) : part
        character.match?(/[\[\]&^\\-]/) ? "\\#{character}" : ::Regexp.escape(character)
      end
      "[#{'^' if negated}#{body}]"
    end

    def flex_escape(escape)
      case (name = escape[1..])
      when /\A[0-7]+\z/ then (name.oct & 0xff).chr(Encoding::UTF_8)
      when /\Ax\h/ then name[1..].hex.chr(Encoding::UTF_8)
      else { "a" => "\a", "b" => "\b", "f" => "\f", "n" => "\n", "r" => "\r", "t" => "\t", "v" => "\v" }.fetch(name, name)
      end
    end

    def translate_action(action, eof: false)
      action = action.to_s.gsub(C_TOKEN) { |token| token.start_with?("/") ? " " : token } if @flex
      value = action.to_s.strip
      return ["skip", true] if value.empty? || value == ";"

      body = if value.start_with?("{") && value.end_with?("}")
        value[1...-1]
      else
        value
      end
      translated = translate_c(body, eof: eof)
      complete = if @flex
        translated.match?(TRANSLATED_ACTION)
      else
        translated.match?(/\A\s*(?:emit\b|skip\b|echo\b|more\b|less\b|begin_state\b|[A-Za-z_]\w*\s*=|#|\z)/)
      end
      unless complete
        source = body.strip.gsub(/\s*\n\s*/, " ")
        warn_incomplete("FLEXR-TODO: manual action translation required: #{source}")
        return ["raise #{"FLEXR-TODO: translate imported action: #{source}".inspect}", false]
      end
      action = translated.lines.map { |line| line.strip.delete_suffix(";") }.reject(&:empty?).join("; ")
      [action.empty? ? "skip" : action, true]
    end

    def translate_c(body, eof:)
      translated = body.dup
      translated.gsub!(/\byytext\b/, "text")
      translated.gsub!(/\byyleng\b/, "text.bytesize")
      translated.gsub!(/\byylineno\b(?!\s*\+\+)/, "lineno")
      translated.gsub!(/\bBEGIN(?:\s*\(\s*(\w+)\s*\)|\s+(\w+))/) do
        "begin_state #{state_expression(::Regexp.last_match(1) || ::Regexp.last_match(2))}"
      end
      translated.gsub!(/\byy_push_state\s*\(\s*(\w+)\s*\)/) { "push_state #{state_expression(::Regexp.last_match(1))}" }
      translated.gsub!(/\byy_pop_state\s*\(\s*\)/, "pop_state")
      translated.gsub!(/\byyless\s*\(\s*([^)]*)\)/, 'less(\1)')
      translated.gsub!(/\byymore\s*\(\s*\)/, "more")
      translated.gsub!(/\bECHO\b/, "echo")
      if @flex
        translated.gsub!(LINE_COUNTER) do
          @warnings << "dropped line counter #{::Regexp.last_match(1) || ::Regexp.last_match(2)}; the lexer tracks lineno"
          ""
        end
        translated.gsub!(/\b(?:return\s*\(?\s*0\s*\)?|yyterminate\s*\(\s*\))\s*(?:;|\z)/, "") if eof
        translated.gsub!(/\byylval(?:(?:\.|->)\w+)*\s*=\s*(#{C_EXPRESSION});\s*return\b\s*(#{C_EXPRESSION});?\s*/) do |source|
          type, value = ::Regexp.last_match.values_at(2, 1)
          (value = c_value(value)) ? "emit #{token_expression(type)}, #{value}\n" : source
        end
      end
      translated.gsub!(/\breturn\b\s*(#{C_EXPRESSION});?\s*/) { "emit #{token_expression(::Regexp.last_match(1))}\n" }
      translated.gsub(/\breturn\s*;/, "skip\n")
    end

    def state_expression(name)
      ":#{%w[INITIAL 0].include?(name) ? 'initial' : name}"
    end

    # The Ruby value of a C expression that converts the matched text.
    def c_value(expression)
      case expression.strip
      when /\A(?:x?strdup\s*\(\s*text\s*\)|text|-?\d+)\z/ then expression[/text|-?\d+/]
      when /\A(?:atoi|atol|atoll)\s*\(\s*text\s*\)\z/ then "text.to_i"
      when /\Astrto(?:l|ll|ul|ull)\s*\(\s*text\s*,\s*(?:NULL|0)\s*,\s*(8|10|16)\s*\)\z/
        ::Regexp.last_match(1) == "10" ? "text.to_i" : "text.to_i(#{::Regexp.last_match(1)})"
      when /\A(?:atof\s*\(\s*text|strtod\s*\(\s*text\s*,\s*(?:NULL|0))\s*\)\z/ then "text.to_f"
      end
    end

    def render
      lines = ["# Generated by flexr import. Review semantic warnings before use.", *(@comments || [])]
      lines << "%emits #{@declared_tokens.join(' ')}" if @declared_tokens&.any?
      lines << "%option caseless" if @caseless
      @states.each { |name, inclusive| lines << "#{inclusive ? '%s' : '%x'} #{name}" }
      lines << "%%"
      @rules.each { |rule| lines << render_rule(rule[:states], rule[:pattern], rule[:action]) }
      @eof_rules.each { |rule| lines << render_rule(rule[:states], "<<EOF>>", rule[:action]) }
      lines.push("%%", "class Lexer < Flexr::Lexer", "end", "").join("\n")
    end

    def render_rule(states, pattern, action)
      prefix = "<#{states.join(',')}>" unless [[], [:initial]].include?(states)
      "#{prefix}#{pattern}  #{action}"
    end

    def token_expression(value)
      value = value.strip
      value = value[1...-1].strip if @flex && value.match?(/\A\([^()]*\)\z/)
      return ":#{value}" if value.match?(/\A[A-Za-z_]\w*\z/)
      return value unless @flex
      return "text[0]" if value.match?(/\A(?:\*\s*text|text\s*\[\s*0\s*\])\z/)

      # Ruby reads escapes such as \n only between double quotes.
      value.match?(/\A'\\[abfnrtv]'\z/) ? "\"#{value[1...-1]}\"" : value
    end

    def add_comment_block(text, label)
      @comments ||= []
      @comments << "  # Imported #{label}:"
      text.each_line { |line| @comments << "  # #{line.chomp}" }
    end

    def warn_incomplete(message)
      @warnings << message
      @complete = false
    end

    def parse_flex_options(text)
      text.scan(/[^\s,="]+(?:\s*=\s*(?:"[^"]*"|[^\s,]+))?/).each do |option|
        next if IGNORED_FLEX_OPTIONS.include?(option[/\A[^\s=]+/])
        next @caseless = true if %w[caseless case-insensitive].include?(option)

        warn_incomplete("unsupported flex option #{option}")
      end
    end

    def warn_rexical_semantic_differences
      @rules.each_index do |first_index|
        ((first_index + 1)...@rules.length).each do |second_index|
          first = @rules[first_index]
          second = @rules[second_index]
          next unless rexical_rules_overlap?(first, second)

          counterexample = rexical_counterexample(first[:raw_pattern], second[:raw_pattern])
          next unless counterexample

          input, first_length, second_length = counterexample
          @warnings << <<~WARNING.chomp
            Rexical rules #{first_index} and #{second_index} differ under first-match vs longest-match: #{input.inspect} is a counterexample; first-match selects rule #{first_index} (#{first_length} bytes), while longest-match selects rule #{second_index} (#{second_length} bytes)
          WARNING
        end
      end
    end

    def rexical_rules_overlap?(first, second)
      first_states = first[:states].empty? ? [:initial] : first[:states]
      second_states = second[:states].empty? ? [:initial] : second[:states]
      first_states.intersect?(second_states)
    end

    def rexical_counterexample(first_pattern, second_pattern)
      regexps = [first_pattern, second_pattern].map { |pattern| ::Regexp.new(pattern) }
      if (automata = regexps.map { |regexp| rexical_dfa(regexp) }) && automata.all?
        candidate = rexical_dfa_counterexample(regexps, automata)
        return candidate if candidate
      end

      rexical_candidate_inputs([first_pattern, second_pattern]).each do |input|
        lengths = rexical_match_lengths(regexps, input)
        return lengths if lengths
      end
      nil
    rescue RegexpError, ArgumentError
      nil
    end

    def rexical_dfa(regexp)
      dfa = Flexr.compile_pattern(regexp)
      return unless dfa.respond_to?(:accepts) && dfa.respond_to?(:transition)

      dfa
    rescue Flexr::Error, RegexpError, ArgumentError
      nil
    end

    def rexical_dfa_counterexample(regexps, automata)
      first, second = automata
      input = Automaton::Analysis.firstmatch_counterexample(first, second)
      input && rexical_match_lengths(regexps, input)
    end

    def rexical_match_lengths(regexps, input)
      matches = regexps.map do |regexp|
        regexp.match(input.dup.force_encoding(regexp.encoding))
      end
      return unless matches.all? { |match| match&.begin(0)&.zero? && !match[0].empty? }

      lengths = matches.map { |match| match[0].bytesize }
      lengths[0] < lengths[1] ? [input, *lengths] : nil
    rescue ArgumentError, EncodingError
      nil
    end

    def rexical_candidate_inputs(patterns)
      characters = (%w[x a b 0 1 _] + patterns.flat_map { |pattern| rexical_candidate_characters(pattern) }).uniq.first(24)
      fragments = patterns.flat_map { |pattern| rexical_literal_fragments(pattern) }
        .reject(&:empty?).uniq.first(24)
      seeds = (fragments + characters).uniq
      candidates = []

      seeds.each do |seed|
        candidates.push(seed, seed * 2, seed * 3)
      end
      fragments.each do |fragment|
        characters.each do |character|
          candidates << "#{fragment}#{character}"
          candidates << "#{character}#{fragment}"
        end
      end
      fragments.combination(2) { |left, right| candidates << "#{left}#{right}" }

      candidates.uniq.each_with_index
        .sort_by { |candidate, index| [candidate.bytesize, index] }.map(&:first)
    end

    def rexical_candidate_characters(pattern)
      escaped = pattern.scan(/\\x([0-9A-Fa-f]{2})|\\(.)/).filter_map do |hex, character|
        if hex
          byte = hex.to_i(16)
          [byte].pack("C").force_encoding(Encoding::UTF_8) if byte < 0x80
        else
          { "n" => "\n", "r" => "\r", "t" => "\t", "f" => "\f", "v" => "\v" }[character] ||
            (character unless %w[d D w W s S A Z b B p P G K].include?(character))
        end
      end
      pattern.each_char.grep(/[A-Za-z0-9_]/) + escaped
    end

    def rexical_literal_fragments(pattern)
      fragments = []
      current = +""
      in_class = false
      escaped = false
      flush = lambda do
        fragments << current unless current.empty?
        current = +""
      end

      pattern.each_char do |character|
        if escaped
          if { "n" => "\n", "r" => "\r", "t" => "\t", "f" => "\f", "v" => "\v" }.key?(character)
            current << { "n" => "\n", "r" => "\r", "t" => "\t", "f" => "\f", "v" => "\v" }.fetch(character)
          elsif character.match?(/[dDwWsSAZbBpPGK]/)
            flush.call
          else
            current << character
          end
          escaped = false
        elsif character == "\\"
          escaped = true
        elsif in_class
          in_class = false if character == "]"
        elsif character == "["
          flush.call
          in_class = true
        elsif character.match?(/[A-Za-z0-9_]/)
          current << character
        else
          flush.call
        end
      end
      flush.call unless current.empty?
      fragments
    end

    def split_rule_line(line)
      source = line.lstrip
      return [nil, nil] if source.empty?

      pattern = source[/\A(?:#{@flex ? FLEX_ATOM : REGEXP_ATOM}|\S)+/m]
      action = source.delete_prefix(pattern).strip
      [pattern, (action unless action.empty?)]
    end

    def brace_delta(text)
      code = text.gsub(C_TOKEN, "")
      code.count("{") - code.count("}")
    end

    def normalize_rexical_line(line)
      stripped = line.strip
      if stripped.match?(%r{\A/}) && (finish = stripped.rindex("/")) && finish.positive?
        pattern = stripped[1...finish]
        rest = stripped[(finish + 1)..].to_s
        "#{pattern} #{rest}\n"
      else
        line
      end
    end
  end
end
