# frozen_string_literal: true

require "strscan"
require_relative "source"

module Flexr
  # Decides which parts of a statically read specification a non-Ruby target can
  # reproduce with the same token kinds, byte ranges, and values. The JavaScript
  # target generates only from specifications without errors here.
  class Portability
    ERROR_CODE = "FLEXR-E038"

    # The type is true when the rule emits its matched text as the type.
    RulePlan = Data.define(:index, :action, :type, :value, :operations, :keyword_remap)

    UNSUPPORTED_OPTIONS = {
      allow_empty_match: "empty matches", indentation: "indentation tokens", input_stack: "input stacks",
      delegation: "lexer delegation", dynamic_delimiters: "runtime delimiters", reject: "candidate rejection"
    }.freeze
    MAX_SAFE_INTEGER = (2**53) - 1
    TEXT_RESULTS = %i[slice upcase downcase replace].freeze
    # JavaScript patterns for the characters that String#strip and String#chomp remove. The lookbehind keeps a long run linear.
    LEADING_SPACE = '^[\0\t-\r ]+'
    TRAILING_SPACE = '(?<![\0\t-\r ])[\0\t-\r ]+$'
    REMOVALS = { strip: "#{LEADING_SPACE}|#{TRAILING_SPACE}", lstrip: LEADING_SPACE, rstrip: TRAILING_SPACE, chomp: '\r\n$|[\r\n]$' }.freeze
    INTEGER = /[+-]?(?:0|[1-9](?:_?\d)*)/
    NUMBER = /#{INTEGER}(?:\.\d(?:_?\d)*)?(?:[eE][+-]?\d(?:_?\d)*)?/
    COMMENTS = /\s*(?:#.*\n\s*)*/
    private_constant :UNSUPPORTED_OPTIONS, :MAX_SAFE_INTEGER, :INTEGER, :NUMBER, :COMMENTS

    attr_reader :diagnostics, :rules, :eof, :trailers

    def initialize(parsed, compiled, backend:)
      @parsed = parsed
      @compiled = compiled
      @backend = backend.to_sym
      @regexp_options = parsed.config.fetch(:options, {}).slice(:unicode, :max_backreference_expansion)
      @diagnostics = []
      @rules = []
      @eof = {}
      @trailers = {}
      @locations = parsed.rule_file.directive_locations
      @class_location = parsed.states.fetch(:initial).fetch(:location)
      analyze
      @diagnostics.sort_by! { |diagnostic| [*Array(diagnostic.location), diagnostic.message] }
      @diagnostics.freeze
      @rules.freeze
      @eof.freeze
      @trailers.freeze
    end

    def portable?
      @diagnostics.none?(&:error?)
    end

    private

    def analyze
      blocker("the firstmatch backend selects rules by Ruby regexp order", @locations[:backend]) if @backend == :firstmatch
      blocker("non-UTF-8 input encodings are not portable", @locations[:encoding]) unless
        @parsed.config.fetch(:encoding) == Encoding::UTF_8
      options = @parsed.config.fetch(:options, {})
      UNSUPPORTED_OPTIONS.each do |name, label|
        next unless options[name] || used?(name)

        blocker("#{label} (#{name}) are not supported by portable targets", @locations[name])
      end
      @parsed.config.fetch(:eof_rules, {}).each_key { |state| analyze_eof(state) }
      @parsed.rule_file.overrides.each do |name, span|
        blocker("an overridden #{name} method is not portable", span)
      end
      @parsed.rules.each { |rule| analyze_rule(rule) }
    end

    def used?(name)
      case name
      when :input_stack then @parsed.uses_input_stack
      when :delegation then @parsed.uses_delegation
      when :dynamic_delimiters then @parsed.uses_dynamic_delimiters
      when :reject then @parsed.uses_reject
      else false
      end
    end

    def analyze_rule(rule)
      compiled_rule = @compiled.rules.fetch(rule.index)
      span = rule.span
      blocker("previous-token filters are not supported by portable targets", span) if rule.after_token || rule.not_after_token
      unless @backend == :firstmatch
        analyze_compiled_rule(compiled_rule, span)
        if compiled_rule.trailing
          @trailers[rule.index] = compiled_rule.trailing_dfa || Flexr.compile_pattern(
            compiled_rule.trailing, encoding: @parsed.config.fetch(:encoding),
            options: @regexp_options
          )
        end
      end

      plan = rule_plan(rule)
      return @rules << nil unless plan

      unknown = plan.operations.filter_map { |operation| operation[1] }.find { |name| !@parsed.states.key?(name) }
      blocker("rule action enters undefined state #{unknown.inspect}", span) if unknown
      @rules << plan
    end

    def analyze_compiled_rule(rule, span)
      blocker("regexp context requires Ruby pattern replay", span) if rule.contextual_patterns
      asts = Array(rule.patterns).grep(::Regexp).map { |regexp| Flexr.parse_pattern(regexp, options: @regexp_options) }
      return unless rule.capture_patterns || Array(rule.tagged_capture_programs).any? ||
        asts.any? { |ast| Regexp::AST.named_capture?(ast) }

      blocker("named captures are not portable", span)
    end

    def analyze_eof(state)
      source, span = @parsed.eof_action_sources.fetch(state)
      steps = action_steps(source, span)
      if steps&.one? && %i[emit skip].include?(steps.first.first)
        action, type, value = steps.first
        if !value || %i[text literal symbol integer].include?(value.first)
          @eof[state] = RulePlan.new(index: nil, action: action, type: type, value: value, operations: [], keyword_remap: false)
          return
        end
      end
      blocker("EOF action must emit a literal or text, or skip", span)
    end

    def rule_plan(rule)
      action = rule.action
      if action == :skip
        RulePlan.new(index: rule.index, action: :skip, type: nil, value: nil, operations: [], keyword_remap: false)
      elsif action.is_a?(Array) && action.first == :emit
        RulePlan.new(index: rule.index, action: :emit, type: action[1], value: [:text], operations: [], keyword_remap: rule.channel.nil?)
      else
        block_plan(rule)
      end
    end

    def block_plan(rule)
      diagnostic_count = @diagnostics.size
      steps = action_steps(rule.action, rule.span)
      unless steps
        if @diagnostics.size == diagnostic_count
          blocker("opaque rule action cannot be reproduced outside Ruby", rule.span,
                  help: "use emit, skip, push, pop, or begin_state with literal arguments")
        end
        return
      end

      emission = steps.reverse_each.find { |step| %i[emit skip].include?(step.first) } || [:skip]
      action, type, value = emission
      RulePlan.new(index: rule.index, action: action, type: type, value: (value if action == :emit),
                   operations: steps.reject { |step| %i[emit skip].include?(step.first) }.freeze, keyword_remap: false)
    end

    # Consume the entire action supplied by RuleFile. A recognized prefix
    # alone says nothing about the effects of the remaining Ruby code.
    def action_steps(source, span)
      scanner = StringScanner.new(source)
      return unless scanner.skip(/proc\{#{COMMENTS}/o)

      steps = []
      loop do
        step = action_step(scanner, span)
        return unless step

        steps << step
        return steps if scanner.skip(/\s*;?#{COMMENTS}\}\z/o)
        return unless scanner.skip(/\s*(?:[;\n]|#.*\n)#{COMMENTS}/o)
      end
    end

    def action_step(scanner, span)
      if scanner.skip(/self\.state\s*=\s*/)
        state = state_name(scanner)
        return [:begin_state, state] if state
        return
      end

      scanner.skip(/self\./)
      return [:skip] if scanner.skip(/skip(?:\(\s*\))?/)
      return [:emit, nil, [:text]] if scanner.skip(/echo(?:\(\s*\))?/)
      return [:pop] if scanner.skip(/pop(?:_state)?(?:\(\s*\))?/)

      name = scanner.scan(/emit|push_state|push|begin_state/)
      return unless name

      parens = scanner.skip(/\(\s*/)
      return unless parens || scanner.skip(/\s+/)

      if name == "emit"
        step = emission(scanner, span)
      elsif (state = state_name(scanner))
        step = [Source::ActionEffects::STATE_OPERATIONS.fetch(name.to_sym), state]
      end
      return if parens && !scanner.skip(/\s*\)/)

      step
    end

    def emission(scanner, span)
      unless scanner.skip(/nil\b/)
        type = scanner.skip(/text\b/) ? true : symbol_name(scanner) || string_value(scanner)
        return unless type
      end
      return [:emit, type, [:text]] unless scanner.skip(/\s*,\s*/)

      value = value_plan(scanner)
      if value && scanner.check(/\s*[);}#]|[ \t]*\n/)
        [:emit, type, value]
      else
        blocker("token value expression cannot be reproduced outside Ruby", span,
                help: "emit text, a literal, or apply a supported String operation directly to text")
        nil
      end
    end

    def state_name(scanner)
      scanner.check(/:/) ? symbol_name(scanner) : string_value(scanner)&.to_sym
    end

    def symbol_name(scanner)
      return unless scanner.skip(/:/)

      (scanner.scan(/[a-zA-Z_]\w*[!?=]?/) || string_value(scanner))&.to_sym
    end

    def string_value(scanner)
      if (literal = scanner.scan(/'(?:\\.|[^'\\])*'/))
        return literal[1...-1].gsub(/\\(['\\])/, '\1')
      end

      literal = scanner.scan(/"(?:\\[abefnrstv"\\#ux]|[^"\\#]|#(?![{@$]))*"/)
      return unless literal
      return literal[1...-1] unless literal.include?("\\")

      # String#undump expects ASCII input and does not decode Ruby's \s.
      escaped = literal.gsub(/\\.|[^\x00-\x7f]/) do |part|
        next part.dump[1...-1] unless part.ascii_only?

        part == "\\s" ? " " : part
      end
      string = escaped.undump
      string if string.valid_encoding?
    rescue RuntimeError
      nil
    end

    def value_plan(scanner)
      return text_plan(scanner) if scanner.skip(/text\b/)

      if (keyword = scanner.scan(/nil|true|false/))
        [:literal, { "nil" => nil, "true" => true, "false" => false }.fetch(keyword)]
      elsif scanner.check(/:/)
        name = symbol_name(scanner)
        [:symbol, name.to_s] if name
      elsif (text = string_value(scanner))
        [:literal, text]
      elsif (literal = scanner.scan(NUMBER))
        number = literal.match?(/[.eE]/) ? Float(literal) : Integer(literal)
        return [:integer, number.to_s] if number.is_a?(Integer) && number.abs > MAX_SAFE_INTEGER

        [:literal, number] if number.finite?
      end
    end

    # Operations after text. A slice or a case conversion gives text that another operation can follow.
    def text_plan(scanner)
      steps = []
      while scanner.check(/[.\[]/) && (steps.empty? || TEXT_RESULTS.include?(steps.last.first))
        step = text_step(scanner)
        return if step.nil? || (step.first == :byteslice && steps.any?)

        steps << step
      end
      steps.length > 1 ? [:chain, steps] : steps.first || [:text]
    end

    def text_step(scanner)
      return slice(scanner, :slice, /\]/) if scanner.skip(/\[\s*/)
      return slice(scanner, :byteslice, /\)/) if scanner.skip(/\.byteslice\(\s*/)
      return [:to_i, (scanner[1] || 10).to_i] if scanner.skip(/\.to_i(?:\(\s*(2|8|10|16)?\s*\))?/)

      return replacement(scanner, scanner[1]) if scanner.skip(/\.(gsub|sub|delete_prefix|delete_suffix|delete)\(\s*/)
      return [:replace, [REMOVALS.fetch(scanner[1].to_sym), "gu", ""]] if scanner.skip(/\.([lr]?strip|chomp)\b(?:\(\s*\))?/)
      return [:length] if scanner.skip(/\.(?:size|length)\b(?:\(\s*\))?/)

      { to_f: [:float], hex: [:to_i, 16], to_sym: [:to_sym], upcase: [:upcase], downcase: [:downcase] }[scanner[1].to_sym] if
        scanner.skip(/\.(to_f|hex|to_sym|upcase|downcase)\b(?:\(\s*\))?/)
    end

    # A JavaScript pattern, its flags, and the text that replaces each match.
    def replacement(scanner, name)
      from = string_value(scanner)
      to = name.end_with?("sub") ? (string_value(scanner) if scanner.skip(/\s*,\s*/)) : ""
      return if from.nil? || from.empty? || to.nil? || to.include?("\\") || !scanner.skip(/\s*\)/)
      # String#delete reads these characters as a range, a negation, or an escape.
      return if name == "delete" && from.length > 1 && from.match?(/[\^\-\\]/)

      literal = from.gsub(%r{[\^$\\.*+?()\[\]{}|/]}) { |character| "\\#{character}" }
      pattern = { "delete" => "[#{literal.sub(/\A-\z/, '\\-')}]", "delete_prefix" => "^#{literal}", "delete_suffix" => "#{literal}$" }.fetch(name, literal)
      [:replace, [pattern, name == "sub" ? "u" : "gu", to]]
    end

    def slice(scanner, kind, close)
      if scanner.scan(/(#{INTEGER})?\s*(\.\.\.?)\s*(#{INTEGER})?\s*#{close}/)
        return unless scanner[1] || scanner[3]

        first = scanner[1]&.to_i
        last = scanner[3]&.to_i
        return if [first, last].compact.any? { |value| value.abs > MAX_SAFE_INTEGER }

        [kind, ["range", first, last, scanner[2] == "..."]]
      elsif scanner.scan(/(#{INTEGER})(?:\s*,\s*(#{INTEGER}))?\s*#{close}/)
        indices = scanner.captures.compact.map(&:to_i)
        return if indices.any? { |value| value.abs > MAX_SAFE_INTEGER }

        [kind, ["index", *indices]]
      end
    end

    def blocker(message, location, help: nil)
      @diagnostics << Diagnostics.error(ERROR_CODE, message, location: location || @class_location, help: help)
    end
  end
end
