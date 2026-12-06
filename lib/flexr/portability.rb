# frozen_string_literal: true

require "prism"
require_relative "source"

module Flexr
  # Decides which parts of a statically read specification a non-Ruby target can
  # reproduce with the same token kinds, byte ranges, and values. The JavaScript
  # target generates only from specifications without errors here.
  class Portability
    ERROR_CODE = "FLEXR-E038"

    RulePlan = Data.define(:index, :action, :type, :value, :operations, :keyword_remap)

    UNSUPPORTED_OPTIONS = {
      allow_empty_match: "empty matches", indentation: "indentation tokens", input_stack: "input stacks",
      delegation: "lexer delegation", dynamic_delimiters: "runtime delimiters", reject: "candidate rejection"
    }.freeze
    LITERAL_NODES = [Prism::NilNode, Prism::TrueNode, Prism::FalseNode, Prism::IntegerNode, Prism::FloatNode,
                     Prism::SymbolNode, Prism::StringNode].freeze
    MAX_SAFE_INTEGER = (2**53) - 1
    private_constant :UNSUPPORTED_OPTIONS, :LITERAL_NODES, :MAX_SAFE_INTEGER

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
      @root = Prism.parse(parsed.source).value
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
      blocker("the firstmatch backend selects rules by Ruby regexp order", dsl_location(:backend)) if @backend == :firstmatch
      blocker("non-UTF-8 input encodings are not portable", dsl_location(:encoding)) unless
        @parsed.config.fetch(:encoding) == Encoding::UTF_8
      options = @parsed.config.fetch(:options, {})
      UNSUPPORTED_OPTIONS.each do |name, label|
        next unless options[name] || used?(name)

        location = name == :indentation ? dsl_location(:indentation) : dsl_location(:option, name)
        blocker("#{label} (#{name}) are not supported by portable targets", location)
      end
      @parsed.config.fetch(:eof_rules, {}).each_key { |state| analyze_eof(state) }
      overrides.each do |node|
        location = node.name_loc
        blocker("an overridden #{node.name} method is not portable", [location.start_offset, location.end_offset])
      end
      @parsed.rules.each { |rule| analyze_rule(rule) }
    end

    def used?(name)
      case name
      when :input_stack then @parsed.uses_input_stack
      when :delegation then @parsed.uses_delegation
      when :dynamic_delimiters then @parsed.uses_dynamic_delimiters
      when :reject then @parsed.respond_to?(:uses_reject) && @parsed.uses_reject
      else false
      end
    end

    def analyze_rule(rule)
      compiled_rule = @compiled.rules.fetch(rule.index)
      span = rule.span
      blocker("dynamic token channels cannot be reproduced outside Ruby", span) if rule.dynamic_channel
      blocker("previous-token filters are not supported by portable targets", span) if rule.respond_to?(:after_token) && (rule.after_token || rule.not_after_token)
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
      span = eof_location(state)
      block = call_at(span)&.block
      steps = action_steps(block)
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
      elsif action == "proc { emit(nil, text) }" && !rule.bind_action
        RulePlan.new(index: rule.index, action: :emit, type: nil, value: [:text], operations: [], keyword_remap: false)
      else
        block_plan(rule)
      end
    end

    def block_plan(rule)
      block = call_at(rule.span)&.block
      diagnostic_count = @diagnostics.size
      steps = action_steps(block)
      unless steps
        if @diagnostics.size == diagnostic_count
          blocker("opaque rule action cannot be reproduced outside Ruby", rule.span,
                  help: "use emit:, skip:, or a block of emit, skip, push, pop, and begin_state calls")
        end
        return
      end

      emission = steps.reverse_each.find { |step| %i[emit skip].include?(step.first) } || [:skip]
      action, type, value = emission
      RulePlan.new(index: rule.index, action: action, type: type, value: (value if action == :emit),
                   operations: steps.reject { |step| %i[emit skip].include?(step.first) }.freeze, keyword_remap: false)
    end

    def action_steps(block)
      return unless block.is_a?(Prism::BlockNode) && block.parameters.nil?
      return [] unless block.body
      return unless block.body.is_a?(Prism::StatementsNode)

      steps = block.body.body.map { |statement| action_step(statement) }
      steps if steps.all?
    end

    def action_step(call)
      return unless call.is_a?(Prism::CallNode) && call.block.nil?
      return unless call.receiver.nil? || call.receiver.is_a?(Prism::SelfNode)

      arguments = Array(call.arguments&.arguments)
      return if arguments.any? { |argument| !argument.is_a?(Prism::Node) || argument.is_a?(Prism::KeywordHashNode) }

      if call.name == :emit
        return unless (1..2).cover?(arguments.length)

        type = token_name(arguments.first)
        return if type == false

        value = arguments.length == 2 ? value_plan(arguments.last) : [:text]
        unless value
          location = arguments.last.location
          blocker("token value expression cannot be reproduced outside Ruby", [location.start_offset, location.end_offset],
                  help: "emit text, a literal, or apply a supported String operation directly to text")
          return
        end

        [:emit, type, value]
      elsif call.name == :skip
        [:skip] if arguments.empty?
      else
        operation = Source::ActionEffects::STATE_OPERATIONS[call.name]
        return unless operation
        return arguments.empty? ? [:pop] : nil if operation == :pop
        return unless arguments.one?

        name = state_name(arguments.first)
        [operation, name] if name
      end
    end

    def token_name(node)
      return nil if node.is_a?(Prism::NilNode)
      return false unless node.is_a?(Prism::SymbolNode)

      name = node.unescaped
      name.valid_encoding? ? name.to_sym : false
    end

    def state_name(node)
      return unless node.is_a?(Prism::SymbolNode) || node.is_a?(Prism::StringNode)

      name = node.unescaped
      name.to_sym if name.valid_encoding?
    end

    def value_plan(node)
      if literal?(node)
        return [:symbol, node.unescaped] if node.is_a?(Prism::SymbolNode)
        return [:integer, node.value.to_s] if node.is_a?(Prism::IntegerNode) && node.value.abs > MAX_SAFE_INTEGER

        return [:literal, literal(node)]
      end
      return [:text] if text_call?(node)
      return unless node.is_a?(Prism::CallNode) && node.block.nil? && text_call?(node.receiver)

      arguments = Array(node.arguments&.arguments)
      case node.name
      when :to_f then [:float] if arguments.empty?
      when :upcase then [:upcase] if arguments.empty?
      when :byteslice then byte_slice(arguments)
      end
    end

    def literal?(node)
      return false unless LITERAL_NODES.any? { |type| node.is_a?(type) }
      return node.value.finite? if node.is_a?(Prism::FloatNode)
      return node.unescaped.valid_encoding? if node.is_a?(Prism::SymbolNode) || node.is_a?(Prism::StringNode)

      true
    end

    def literal(node)
      case node
      when Prism::NilNode then nil
      when Prism::TrueNode then true
      when Prism::FalseNode then false
      when Prism::StringNode then node.unescaped
      else node.value
      end
    end

    def text_call?(node)
      node.is_a?(Prism::CallNode) && node.name == :text && node.receiver.nil? && node.arguments.nil? &&
        node.block.nil?
    end

    def byte_slice(arguments)
      if arguments.one? && (range = arguments.first).is_a?(Prism::RangeNode)
        endpoints = [range.left, range.right]
        return unless endpoints.all? { |endpoint| endpoint.nil? || safe_index?(endpoint) }

        return [:byteslice, ["range", *endpoints.map { |endpoint| endpoint&.value }, range.exclude_end?]]
      end
      return unless (1..2).cover?(arguments.length) && arguments.all? { |argument| safe_index?(argument) }

      [:byteslice, ["index", *arguments.map(&:value)]]
    end

    def safe_index?(node)
      node.is_a?(Prism::IntegerNode) && node.value.abs <= MAX_SAFE_INTEGER
    end

    def blocker(message, location, help: nil)
      @diagnostics << Diagnostics.error(ERROR_CODE, message, location: location || @class_location, help: help)
    end

    def call_at(span)
      unless @calls
        @calls = {}
        each_node(@root) do |node|
          @calls[[node.location.start_offset, node.location.end_offset]] = node if node.is_a?(Prism::CallNode)
        end
      end
      @calls[span]
    end

    def dsl_location(name, argument = nil)
      node = lexer_body_calls.find do |call|
        next false unless call.name == name
        next true unless argument

        Array(call.arguments&.arguments).any? { |value| value.is_a?(Prism::SymbolNode) && value.unescaped == argument.to_s }
      end
      node && [node.location.start_offset, node.location.end_offset]
    end

    def eof_location(state)
      edit = @parsed.dsl_edits.reverse_each.find do |_, _, replacement|
        replacement.start_with?("__flexr_bind_generated_eof(#{state.inspect}, ")
      end
      edit&.take(2)
    end

    def lexer_body_calls
      @lexer_body_calls ||= begin
        klass = lexer_class
        klass ? each_node(klass).select { |node| node.is_a?(Prism::CallNode) && node.receiver.nil? } : []
      end
    end

    def lexer_class
      start = @class_location.first
      each_node(@root).find { |node| node.is_a?(Prism::ClassNode) && node.location.start_offset == start }
    end

    def overrides
      klass = lexer_class
      return [] unless klass&.body

      each_node(klass.body).select do |node|
        next false unless node.is_a?(Prism::DefNode)

        if node.receiver
          Lexer.respond_to?(node.name, true)
        else
          Lexer.method_defined?(node.name) || Lexer.private_method_defined?(node.name)
        end
      end
    end

    def each_node(root)
      return enum_for(__method__, root) unless block_given?

      stack = [root]
      until stack.empty?
        node = stack.pop
        yield node
        stack.concat(node.compact_child_nodes.reverse)
      end
    end
  end
end
