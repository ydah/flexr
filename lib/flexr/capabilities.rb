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
      evidence[:reject] ||= [] if options[:reject] || (source.respond_to?(:reject_states) && source.reject_states&.any?)
      parser_options = { unicode: options[:unicode] == true }
      if options.key?(:max_backreference_expansion) &&
         Regexp::Parser.instance_method(:initialize).parameters.include?(%i[key max_backreference_expansion])
        parser_options[:max_backreference_expansion] = options[:max_backreference_expansion]
      end
      shortest = Array(options[:shortest_states])
      evidence[:shortest_states] = shortest.filter_map { |state| source.states.fetch(state)[:location] } if shortest.any?

      compiled.rules.each do |rule|
        declaration = source.rules.fetch(rule.index)
        names = []
        names << :priority unless rule.priority.zero?
        names << :channels if rule.channel
        names << :trailing_context if rule.trailing
        names << :token_filters if rule.respond_to?(:after_token) && (rule.after_token || rule.not_after_token)
        names << :reject if declaration.respond_to?(:rejects) && declaration.rejects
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
    private_class_method :regexp_features, :ast_features
  end
end
