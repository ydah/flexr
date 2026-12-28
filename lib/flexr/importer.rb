# frozen_string_literal: true

require_relative "runtime" unless defined?(Flexr::Lexer)

module Flexr
  class Importer
    Result = Struct.new(:source, :warnings, :complete?, keyword_init: true)

    class UnsupportedFormatError < CompileError; end

    # Flexr behaves this way already, or the option only tunes the generated C.
    IGNORED_FLEX_OPTIONS = %w[yylineno noyywrap nounput noinput noyy_top_state case-sensitive nocaseless
                              never-interactive always-interactive interactive batch 8bit warn nowarn noline nodefault stack
                              outfile prefix header-file reentrant bison-bridge bison-locations extra-type c++
                              nostdinit nounistd noreject].freeze
    CLASS = /\[\^?\]?(?:\[:\^?\w+:\]|\\.|[^\]\\])*\]/m
    # One repeated character, alone or before lookahead.
    REPEATED = /\A(\\[^bBAzZGKkgpP1-9]|#{CLASS}|[^\\()\[\]{}|*+?^$])\*(?=\z|\(\?=)/
    LITERAL_NAME = /\\[pPu]\{[^}]*\}|\\.|\{(?=[A-Z][a-zA-Z0-9_]*\})/m
    REGEXP_ATOM = /\\.|#{CLASS}/m
    FLEX_ATOM = /\\(?:[0-7]{1,3}|x\h{1,2}|.)|"(?:\\.|[^"\\])*"|#{CLASS}/m
    FLEX_TOKEN = %r{#{FLEX_ATOM}|\{[^{}]*\}|\(\?[a-z-]*:|\(\?\#[^)]*\)|/\*.*?\*/|.}m
    # Only (?x:...) can contain unquoted spaces and comments.
    FLEX_PATTERN = %r{(?<comment>\(\?\#[^)]*\)){0}
                      (?<extended>\(\?[is]*x[is]*(?:-[is]+)?:(?:/\*.*?\*/|\g<nested>)*\)){0}
                      (?<nested>#{FLEX_ATOM}|\g<comment>|\((?:/\*.*?\*/|\g<nested>)*\)|[^()]){0}
                      \A(?:#{FLEX_ATOM}|\g<comment>|\g<extended>|\S)+}mx
    # A regexp that flex_regexp wrote, which escapes every bracket inside a class.
    REGEXP_TOKEN = /\\.|(?<class>\[(?:\\.|\[:\^?\w+:\]|\g<class>|[^\[\]\\])*\])|\(\?[a-z-]*:|\{\d+(?:,\d*)?\}|./m
    # A repeated character or class that is repeated again, such as {WS}* if WS is [ \t]+. Ruby warns about it.
    NESTED_REPEAT = /(?<class>\[(?:\\.|\[:\^?\w+:\]|\g<class>|[^\[\]\\])*\]){0}
                     \(\?:(?<atom>\g<class>|\\[^bBAzZGKkgpP1-9]|[^\\()\[\]{}|*+?^$])(?<inner>[*+?])\)(?<outer>[*+?])(?![*+?{])|\\.|\g<class>/mx
    LETTERS = [*"a".."z", *"A".."Z"].freeze
    C_TOKEN = %r{"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|/\*.*?\*/|//[^\n]*}m
    C_EXPRESSION = /(?:'(?:\\.|[^'\\])*'|[^;'])+/
    LINE_COUNTER = /(?:\+\+\s*(\w*line\w*)|\b(\w*line\w*)\s*\+\+)\s*(?:;|\z)/i
    # A call of a function that the flex scanner defines, with arguments that Ruby reads the same way.
    CALL_ARGUMENT = /text(?:\.bytesize|\[0\])?|lineno|-?\d+|"(?:\\.|[^"\\#])*"|'[^'\\]'/
    # Bison's C++ parsers make a token from its value and its location, such as yy::parser::make_NAME(yytext, loc).
    MADE_TOKEN = /\breturn\s+(?:\w+::)+make_(\w+)\s*\((#{C_EXPRESSION})?\)\s*;\s*/
    TOKEN_LOCATION = /(?:\A|,)\s*(?:\w+(?:\.|->))*(?:yyl|\w+_)?loc(?:ation)?\s*\z/
    CALL = /(?<![.\w])([A-Za-z_]\w*)\(\s*(?:#{CALL_ARGUMENT}(?:\s*,\s*#{CALL_ARGUMENT})*)?\s*\)/
    RESERVED_CALL = /\A(?:yy(?!error\z)\w*|unput|input|if|while|for|switch|sizeof|return|alias|and|begin|class|def|defined|end|ensure|
                        false|in|module|next|nil|not|or|redo|rescue|retry|self|super|then|true|undef|unless|until|when|yield)\z/x
    EMITTED_TYPE = /:\w+|'(?:\\['\\]|[^'\\])'|"\\\w"|text\[0\]|#{CALL}/
    EMITTED_VALUE = /#{CALL}|text(?:\.to_[if](?:\(\d+\))?)?|-?\d+/
    TRANSLATED_STATEMENT = /emit\ (?:#{EMITTED_TYPE})(?:,\ (?:#{EMITTED_VALUE}))?|skip|echo|more|pop_state|reject!|
                            less\((?:text\.bytesize|[\d\s+-])+\)|(?:begin|push)_state\ :\w+|#{CALL}/x
    EFFECT_BEFORE_REJECT = /\b(?:emit|echo|more|less|\w+_state)\b.*\breject!/m
    TRANSLATED_ACTION = /\A\s*(?:(?:#{TRANSLATED_STATEMENT})?\s*(?:[;\n]\s*|\z))*\z/
    PATTERN_LITERAL = /[^\[\](){}|*+?.^$\\]/
    private_constant :PATTERN_LITERAL, :IGNORED_FLEX_OPTIONS, :CLASS, :REGEXP_ATOM, :FLEX_ATOM, :FLEX_TOKEN, :C_TOKEN,
                     :FLEX_PATTERN, :REGEXP_TOKEN, :NESTED_REPEAT, :LETTERS, :C_EXPRESSION, :CALL_ARGUMENT, :CALL, :RESERVED_CALL,
                     :EFFECT_BEFORE_REJECT,
                     :MADE_TOKEN, :TOKEN_LOCATION, :LINE_COUNTER, :EMITTED_TYPE, :EMITTED_VALUE, :TRANSLATED_STATEMENT, :TRANSLATED_ACTION

    def self.import(path, from: nil)
      return new(path, File.binread(path)).run unless from
      raise ArgumentError, "unsupported import format: #{from.inspect}" unless from == :oedipus_lex
      raise UnsupportedFormatError, "oedipus_lex import expects a .rex file" unless File.extname(path).downcase == ".rex"

      require_relative "importer/oedipus_lex"
      OedipusLex.new(path, File.binread(path)).run
    end

    # Quote rule-file delimiters without doubling existing regexp escapes.
    def self.rule_pattern(pattern, references: false)
      # A name in braces is literal in a Ruby regexp, but it refers to a definition in a rule file.
      pattern = pattern.gsub(LITERAL_NAME) { |part| part.start_with?("\\") ? part : "\\{" } unless references
      pattern.gsub(%r{\\.|["/ \t]}) { |part| part.start_with?("\\") ? part : "\\#{part.tr("\t", 't')}" }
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
        require_relative "importer/rexical"
        extend Rexical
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
      separate_initial_state
      add_comment_block(footer, "footer") unless footer.strip.empty?
    end

    def parse_declarations(text)
      text = text.gsub(%r{^%(?:top[ \t]*)?\{[^\n]*\n.*?^%?\}[^\n]*\n?|^\s*/\*.*?\*/}m) do |block|
        add_comment_block(block, "declaration")
        "\n"
      end
      text.each_line do |line|
        stripped = line.strip
        case stripped
        # flex ignores the old table sizes, such as %p 5000.
        when "", /^%\{/, /^%(?:[aceknopr]\s*\d*$|pointer|array)/
          next
        when /^%([xs])\w*\s+(.+)/
          inclusive = ::Regexp.last_match(1) == "s"
          ::Regexp.last_match(2).split.each { |name| @states[name] = inclusive }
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
          finish = line.lstrip.start_with?("%") ? /%\}/ : %r{\*/}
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

        if @flex && line.strip.match?(/\A<[^<>]+>\z/)
          brace = (index...lines.length).find { |number| !lines[number].strip.empty? }
          if brace && lines[brace].match?(/\A\s*\{(?:\s|\z)/)
            line = "#{line.strip}#{lines[brace].lstrip}"
            index = brace + 1
          end
        end

        # flex takes the text after the brace, such as a comment, as C code.
        if (scope = line.strip[@flex ? /\A<[^<>]+>(?=\{(?:\s|\z))/ : /\A<[^<>]+>(?=\{\z)/])
          @scopes << extract_states(scope).first
          _, index = collect_action(line.partition("{").last, lines, index) if @flex
          next
        elsif @scopes.any? && line.strip.match?(@flex ? /\A\}(?:\s|\z)/ : /\A\}\z/)
          @scopes.pop
          _, index = collect_action(line.partition("}").last, lines, index) if @flex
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
      warn_less_after_more
      return if @shared.empty?

      warn_incomplete("no rule follows an action of |")
      @shared.each { |shared| shared[:action] = "skip" }
    end

    def warn_less_after_more
      return unless [/\bless\(/, /\bmore\b/].all? { |call| @rules.any? { |rule| rule[:action]&.match?(call) } }

      @warnings << "after yymore, yyless counts the kept text too, but less counts only the current match; review the less calls"
    end

    def collect_action(action, lines, index)
      return [action, index] unless action.lstrip.start_with?("{") || (@flex && open_action?(action))

      action = "#{action}\n"
      while open_action?(action) && index < lines.length
        action = "#{action}#{lines[index]}"
        index += 1
      end
      warn_incomplete("unterminated flex action") if open_action?(action)
      [action, index]
    end

    def open_action?(action)
      code = action.gsub(C_TOKEN, "")
      code.count("{") > code.count("}") || (@flex && code.include?("/*"))
    end

    # A Flexr rule for the initial state also runs in inclusive states. In flex, <INITIAL> is only the initial state.
    def separate_initial_state
      inclusive = @states.select { |_, value| value }.keys.map(&:to_sym)
      return if @rules.none? { |rule| rule[:states].include?(:initial) && (inclusive - rule[:states]).any? }

      @states = @states.transform_values { false }
      @rules.each { |rule| rule[:states] = [:initial, *inclusive] if rule[:states].empty? }
    end

    def add_rule(pattern, action)
      states, pattern = extract_states(pattern)
      rule = { states: (@scopes.flatten + states).uniq }
      if pattern == "<<EOF>>"
        # Without a state, flex adds the action to every state that has none yet.
        rule[:states] = [:initial, *@states.keys.map(&:to_sym)] - @eof_rules.flat_map { |other| other[:states] } if @flex && rule[:states].empty?
        @eof_rules << rule
      else
        expanded = expand_macros(pattern)
        first, *others = @flex ? normalize_pattern(expanded) : [Importer.rule_pattern(expanded)]
        rule.update(pattern: first, raw_pattern: expanded)
        rules = [rule, *others.map { |other| rule.merge(pattern: other) }]
        @rules.concat(rules)
      end
      @shared.concat(rules || [rule])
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
          match = ::Regexp.last_match
          expression = @macros[match[1]]
          next part unless expression

          # flex also leaves a name at the end of trailing context without parentheses.
          plain = @flex && (expression.match?(/\A\^|\$\z/) || (match.post_match.empty? && match.pre_match.gsub(%r{#{atom}|/\*.*?\*/}m, "").include?("/")))
          plain ? expression : "(?:#{expression})"
        end
        break if before == result
      end
      warn_incomplete("unresolved flex macro in #{pattern}") if result.gsub(atom, "").match?(/\{[A-Za-z_][\w-]*\}/)
      result
    end

    # The rule-file patterns that together match what a flex pattern matches.
    def normalize_pattern(pattern)
      tokens = plain_tokens(pattern)
      warn_incomplete("unterminated quoted flex pattern: #{pattern}") if tokens.include?('"')
      # In flex, $ needs a newline after the match and does not accept the end of input.
      tokens = [*tokens[0...-1], "/", "\\n"] if tokens.last == "$"
      anchored = tokens.first == "^"
      tokens = tokens.drop(1) if anchored
      slash = tokens.index("/") || tokens.length
      # flex accepts patterns such as [^*]* that match an empty string, but such a match cannot consume input.
      _, head = consuming_regexp(flex_regexp(tokens[0...slash]))
      unless head
        warn_incomplete("pattern matches only an empty string: #{pattern}")
        head = "(?:)"
      end
      head = "(?:#{head})" if anchored && head.include?("|")
      body = "#{'^' if anchored}#{Importer.rule_pattern(head, references: true)}"
      return [body] if slash >= tokens.length

      trailing, consuming = consuming_regexp(flex_regexp(tokens.drop(slash + 1)))
      patterns = []
      patterns << "#{body}/#{Importer.rule_pattern(consuming, references: true)}" if consuming
      patterns << body unless consuming == trailing
      patterns
    end

    # The tokens of a pattern without its comments and the spaces of (?x:...), where # has no meaning.
    def plain_tokens(pattern)
      extended = [false]
      pattern.scan(FLEX_TOKEN).flat_map do |token|
        case token
        when /\A\(\?\#/ then next []
        when /\A\(/
          enabled, disabled = token[/[a-z-]+/].to_s.split("-", 2)
          extended << ((extended.last || enabled.to_s.include?("x")) && !disabled.to_s.include?("x"))
          next token.delete("x").sub("-:", ":")
        when ")" then extended.pop if extended.size > 1
        when /\A\s\z/ then next [] if extended.last
        when %r{\A/\*.} then next extended.last ? [] : token.scan(/#{FLEX_ATOM}|./m)
        end
        token
      end
    end

    def flex_regexp(tokens)
      parts = []
      caseless = [@caseless]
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
          operator == "{+}" ? "[#{left}#{flex_class(token)}]" : flex_difference(left, flex_class(token), caseless.last)
        when "{-}", "{+}" then next
        when /\A\\/ then ::Regexp.escape(flex_escape(token))
        when /\A\(/
          enabled, disabled = token.delete("(?:").split("-", 2)
          caseless << ((caseless.last || enabled.to_s.include?("i")) && !disabled.to_s.include?("i"))
          token == "(" ? "(?:" : token.tr("s", "m")
        when ")"
          caseless.pop if caseless.size > 1
          token
        when "^", "$" then "\\#{token}"
        else token
        end
      end
      parts.join.gsub(NESTED_REPEAT) do |source|
        atom, inner, outer = ::Regexp.last_match.values_at(:atom, :inner, :outer)
        next source unless atom

        "#{atom}#{inner == outer ? inner : '*'}"
      end
    end

    # Without case, flex removes both cases of each letter.
    def flex_difference(left, right, caseless)
      return "[#{left}&&[^#{right}]]" unless caseless

      kept, removed = [left, right].map { |part| ::Regexp.new(part, ::Regexp::IGNORECASE) }
      letters = LETTERS.select { |letter| kept.match?(letter) && !removed.match?(letter) }
      "[[#{left}&&[^#{right}]&&[^a-zA-Z]]#{letters.join}]"
    end

    # The regexp, and the regexp without its empty match or nil if it has no other match.
    def consuming_regexp(source)
      tokens = []
      source.scan(REGEXP_TOKEN) { tokens << ::Regexp.last_match(0) }
      consuming_alternatives(tokens)
    end

    # The two sources of each part are equal if it always consumes input.
    def consuming_alternatives(tokens)
      branches = [[]]
      until tokens.empty? || tokens.first == ")"
        token = tokens.shift
        next branches << [] if token == "|"

        part = [token, token]
        if token.start_with?("(")
          part = consuming_alternatives(tokens).map { |inner| inner && "#{token}#{inner})" }
          tokens.shift
        end
        repeated = false
        while tokens.first&.match?(/\A(?:[*+?]\z|\{\d)/)
          # flex repeats the repetition where Ruby would read a lazy or possessive quantifier.
          part = part.map { |source| source && "(?:#{source})" } if repeated
          part = consuming_repeat(*part, tokens.shift)
          repeated = true
        end
        branches.last << part
      end
      consuming = branches.flat_map do |parts|
        whole = parts.map(&:first)
        next [whole.join] if parts.any? { |full, rest| full == rest }

        parts.each_index.filter_map { |index| [parts[index].last, *whole.drop(index + 1)].join if parts[index].last }
      end
      [branches.map { |parts| parts.map(&:first).join }.join("|"), (consuming.join("|") unless consuming.empty?)]
    end

    def consuming_repeat(full, rest, quantifier)
      minimum, maximum = { "*" => [0, nil], "+" => [1, nil], "?" => [0, 1] }.fetch(quantifier) do
        first, comma, last = quantifier[1...-1].partition(",")
        [first.to_i, comma.empty? ? first.to_i : (last.to_i unless last.empty?)]
      end
      repeated = "#{full}#{quantifier}"
      return [repeated, nil] if rest.nil? || maximum&.zero?
      return [repeated, repeated] if full == rest && minimum.positive?

      [repeated, case maximum
                 when nil then "#{rest}+"
                 when 1 then rest
                 else "#{rest}{1,#{maximum}}"
                 end]
    end

    def flex_class(token)
      negated = token.start_with?("[^")
      body = token[(negated ? 2 : 1)...-1].gsub(/\[:\^?\w+:\]|\\(?:[0-7]{1,3}|x\h{1,2}|.)|[\[\]&]/m) do |part|
        next part.downcase if part.start_with?("[:")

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
        translated.match?(TRANSLATED_ACTION) && !translated.match?(EFFECT_BEFORE_REJECT) && calls_imported?(translated)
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

    # Whether each called function can become a method of the lexer.
    def calls_imported?(translated)
      names = translated.scan(/#{C_TOKEN}|(#{CALL})/).filter_map(&:last) - %w[less]
      return false if names.any? { |name| name.match?(RESERVED_CALL) || Lexer.method_defined?(name) || Lexer.private_method_defined?(name) }

      (names - (@functions ||= [])).uniq.each do |name|
        @functions << name
        warn_incomplete("FLEXR-TODO: write the function #{name} as a method of the lexer")
      end
      true
    end

    def translate_c(body, eof:)
      strings = []
      # Numbers stand in for string literals, so that the changes below do not reach their text.
      translated = body.gsub(C_TOKEN) do |token|
        next token unless @flex && token.start_with?('"')

        "\"#{(strings << token).size - 1}\""
      end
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
        translated.gsub!(/\bREJECT\b/, "reject!")
        translated.gsub!(/\b(?:break|continue)\s*;/, "skip;")
        translated.gsub!(/\b([A-Za-z_]\w*)\s+\((?=[^()]*\)\s*(?:[;)]|\z))/) { |call| call.match?(/\Areturn\b/) ? call : "#{::Regexp.last_match(1)}(" }
        translated.gsub!(LINE_COUNTER) do
          @warnings << "dropped line counter #{::Regexp.last_match(1) || ::Regexp.last_match(2)}; the lexer tracks lineno"
          ""
        end
        translated.gsub!(/\b(?:return\s*\(?\s*0\s*\)?|yyterminate\s*\(\s*\))\s*(?:;|\z)/, "") if eof
        translated.gsub!(/\byylval(?:(?:\.|->)\w+)*\s*=\s*(#{C_EXPRESSION});\s*return\b\s*(#{C_EXPRESSION});?\s*/) do |source|
          type, value = ::Regexp.last_match.values_at(2, 1)
          (value = c_value(value)) ? "emit #{token_expression(type)}, #{value}\n" : source
        end
        translated.gsub!(MADE_TOKEN) do |source|
          type = ::Regexp.last_match(1)
          value = ::Regexp.last_match(2).to_s.sub(TOKEN_LOCATION, "").strip
          next "emit :#{type}\n" if value.empty?

          (value = c_value(value)) ? "emit :#{type}, #{value}\n" : source
        end
      end
      translated.gsub!(/\breturn\b\s*(#{C_EXPRESSION});?\s*/) { "emit #{token_expression(::Regexp.last_match(1))}\n" }
      translated.gsub!(/\breturn\s*;/, "skip\n")
      translated.gsub(/"(\d+)"/) { |number| strings.fetch(::Regexp.last_match(1).to_i, number) }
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
      when /\A#{CALL}\z/ then expression.strip
      end
    end

    def render
      lines = ["# Generated by flexr import. Review semantic warnings before use.", *(@comments || [])]
      lines << "%emits #{@declared_tokens.join(' ')}" if @declared_tokens&.any?
      lines << "%option caseless" if @caseless
      @states.each { |name, inclusive| lines << "#{inclusive ? '%s' : '%x'} #{name}" }
      lines << "%%"
      @rules.each { |rule| lines << render_rule(rule[:states], rule[:pattern], rule[:action]) }
      @eof_rules.reject { |rule| @flex && rule[:states].empty? }.each { |rule| lines << render_rule(rule[:states], "<<EOF>>", rule[:action]) }
      lines.push("%%", "class #{@class_name || 'Lexer'} < Flexr::Lexer", *function_stubs, "end", "").join("\n")
    end

    def function_stubs
      (@functions || []).flat_map do |name|
        ["  def #{name}(*)", "    raise #{"FLEXR-TODO: write the function #{name} in Ruby".inspect}", "  end"]
      end
    end

    def render_rule(states, pattern, action)
      states = ["*"] if states.size > 1 && ([:initial, *@states.keys.map(&:to_sym)] - states).empty?
      prefix = "<#{states.join(',')}>" unless [[], [:initial]].include?(states)
      "#{prefix}#{pattern}  #{action}"
    end

    def token_expression(value)
      value = value.strip
      value = value[1...-1].strip if @flex && value.match?(/\A\((?:[^()]|\([^()]*\))*\)\z/)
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
        next if option.start_with?("noyy") || IGNORED_FLEX_OPTIONS.include?(option[/\A[^\s=]+/])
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
      # A rule without a state also runs in every inclusive state.
      unprefixed = [:initial, *@states.select { |_, inclusive| inclusive }.keys.map(&:to_sym)]
      first_states, second_states = [first, second].map { |rule| rule[:states].empty? ? unprefixed : rule[:states] }
      first_states.intersect?(second_states)
    end

    def rexical_counterexample(first_pattern, second_pattern)
      regexps = [first_pattern, second_pattern].map { |pattern| ::Regexp.new(pattern, @caseless ? ::Regexp::IGNORECASE : 0) }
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
        regexp.match(input.dup.force_encoding(Encoding::UTF_8))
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
      pattern.each_char.grep(PATTERN_LITERAL) + escaped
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
        elsif character.match?(PATTERN_LITERAL)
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

      pattern = source[@flex ? FLEX_PATTERN : /\A(?:#{REGEXP_ATOM}|\S)+/m]
      action = source.delete_prefix(pattern).strip
      [pattern, (action unless action.empty?)]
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
