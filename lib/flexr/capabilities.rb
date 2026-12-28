# frozen_string_literal: true

module Flexr
  Capabilities = Data.define(:names, :evidence) do
    def include?(name) = names.include?(name)

    def self.derive(source, compiled, backend:, parser_contexts: false)
      evidence = source.capability_locations.transform_values(&:dup)
      selection = backend == :firstmatch ? :firstmatch : :longest
      evidence[selection] ||= []
      evidence[:parser_contexts] = [] if parser_contexts
      options = source.config.fetch(:options, {})
      evidence[:reject] ||= [] if options[:reject] || source.reject_states&.any?
      { input_stack: :input_stack, delegation: :delegation, dynamic_delimiters: :delimiters }.each do |option, name|
        (evidence[name] ||= []) << source.rule_file.directive_locations[option] if options[option]
      end
      source.eof_action_sources.each_value { |action, span| action_features(action, span, evidence) }
      parser_options = options.slice(:max_backreference_expansion).merge(unicode: options[:unicode] == true)
      shortest = Array(options[:shortest_states])
      evidence[:shortest_states] = shortest.filter_map { |state| source.states.fetch(state)[:location] } if shortest.any?

      compiled.rules.each do |rule|
        declaration = source.rules.fetch(rule.index)
        names = []
        action_features(declaration.action_source, declaration.span, evidence) if
          declaration.bind_action && !Source::ActionEffects.value_steps(declaration)
        names << :priority unless rule.priority.zero?
        names << :channels if rule.channel
        names << :trailing_context if rule.trailing
        names << :token_filters if rule.after_token || rule.not_after_token
        names << :reject if declaration.rejects
        names << :captures if rule.capture_patterns
        names << :tagged_captures if rule.tagged_capture_programs&.any?
        names << :opaque_actions if declaration.bind_action && declaration.action_steps.nil?
        (rule.patterns + [rule.trailing]).each do |pattern|
          regexp_features(pattern, source.config.fetch(:encoding), parser_options, names)
        end
        names.uniq.each { |name| (evidence[name] ||= []) << declaration.span }
      end

      evidence = evidence.sort.to_h.transform_values do |locations|
        locations.compact.uniq.sort.map { |location| location.dup.freeze }.freeze
      end.freeze
      new(names: evidence.keys.to_set.freeze, evidence: evidence)
    end

    # Rule actions are Ruby text. Recognize direct calls at statement boundaries
    # and use explicit %option declarations for features invoked indirectly.
    def self.action_features(action, span, evidence)
      action.scan(/(?:\A|[;{\n])\s*(?:self\.)?(more|less|push_input|delegate|scan_until(?:_line)?)\b(?![!?:=])/) do |call|
        name = case call.first
               when "more", "less" then :more_less
               when "push_input" then :input_stack
               when "delegate" then :delegation
               when "scan_until", "scan_until_line" then :delimiters
               end
        (evidence[name] ||= []) << span
      end
    end

    def self.regexp_features(pattern, encoding, parser_options, names)
      case pattern
      when ::Regexp
        encoding = Encoding::BINARY if pattern.encoding == Encoding::BINARY
        ast = Regexp::Parser.new(pattern.source, options: pattern.options, encoding: encoding, **parser_options).parse
        ast_features(ast, names)
      when Pattern
        if pattern.operation == :regexp
          ast = Regexp::Parser.new(pattern.operands.first, encoding: encoding, **parser_options).parse
          ast_features(ast, names)
        else
          pattern.operands.each { |operand| regexp_features(operand, encoding, parser_options, names) }
        end
      end
    end

    def self.ast_features(node, names)
      case node
      when Regexp::AST::Anchor
        names << (%i[bol source_start line_start].include?(node.kind) ? :start_anchors : :end_anchors)
      when Regexp::AST::WordBoundary
        names << :word_boundary
      when Regexp::AST::Lookahead
        names << :lookahead
        ast_features(node.child, names)
      when Regexp::AST::Lookbehind
        names << :lookbehind
        ast_features(node.child, names)
      when Regexp::AST::Seq, Regexp::AST::Alt
        node.children.each { |child| ast_features(child, names) }
      when Regexp::AST::Star, Regexp::AST::Repeat, Regexp::AST::Absence, Regexp::AST::NamedCapture
        ast_features(node.child, names)
      end
    end
    private_class_method :action_features, :regexp_features, :ast_features
  end
end
