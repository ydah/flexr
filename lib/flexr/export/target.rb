# frozen_string_literal: true

require_relative "../source/semantic_diff"

module Flexr
  module Export
    # Raised when a specification cannot be exported. Carries every blocker that was found.
    class Unsupported < CompileError
      attr_reader :diagnostics

      def initialize(diagnostics)
        @diagnostics = diagnostics.dup.freeze
        super(diagnostics.first.message, diagnostic: diagnostics.first)
      end
    end

    # The model an exporter checks its output against. Each check names a `verify_<check>!` method of the target.
    Semantics = Data.define(:description, :checks)

    # Shared exporter pipeline. A target lists what it cannot represent (`blockers`), builds one entry per rule
    # pattern in the order the target engine tries them, proves rule selection against the target's semantics,
    # and writes the target format.
    class Target
      # projection: Regexp tried by the ordered model. source: the pattern written in the target's syntax.
      # region: Lines::Region when the rule spans lines. run: code point ranges X when the rule is `X+` and X
      # contains a line feed, so a line-based engine resumes the run on the next line.
      Entry = Data.define(:rule, :effect, :projection, :source, :region, :run) do
        def initialize(region: nil, run: nil, **) = super
      end
      UNSUPPORTED_OPTIONS = %i[allow_empty_match indentation keyword_tables input_stack delegation dynamic_delimiters].freeze
      CONSTANT_NAME = /\A[A-Z][A-Za-z0-9_]*\z/
      private_constant :UNSUPPORTED_OPTIONS, :CONSTANT_NAME

      class Blocked < StandardError
        attr_reader :diagnostic

        def initialize(diagnostic)
          @diagnostic = diagnostic
          super(diagnostic.message)
        end
      end
      private_constant :Blocked

      def initialize(parsed, compiled:, backend:, token_map: {}, limit: 100_000)
        @parsed = parsed
        @compiled = compiled
        @backend = backend.to_sym
        @encoding = parsed.config.fetch(:encoding)
        @options = parsed.config.fetch(:options, {}).merge(max_dfa_states: limit)
        @token_map = validate_token_map(token_map)
      end

      def name = raise NotImplementedError

      def semantics = raise NotImplementedError

      def blockers
        return @blockers if @blockers

        found = []
        collect(found) { validate_spec! }
        entries = []
        ordered_rules.each do |rule|
          collect(found) do
            unsupported!("#{label} export cannot represent previous-token filters (after_token: or not_after_token:)", rule.span) if
              rule.respond_to?(:after_token) && (rule.after_token || rule.not_after_token)
            effect = action_effect(rule)
            check_effect!(rule, effect)
            unsupported!("#{label} export cannot represent trailing context", rule.span) if rule.trailing
            entries.concat(rule.patterns.map { |pattern| entry(rule, pattern, effect) })
          end
        end
        collect(found) { check_entries!(entries) } if found.empty?
        @entries = entries.freeze
        @blockers = found.freeze
      end

      def generate
        found = blockers
        raise Unsupported, found unless found.empty?

        semantics.checks.each { |check| send(:"verify_#{check}!", @entries) }
        emit(@entries)
      rescue Blocked => e
        raise Unsupported, [e.diagnostic]
      end

      private

      def label = raise NotImplementedError
      def token_names = raise NotImplementedError
      def entry(_rule, _pattern, _effect) = raise NotImplementedError
      def emit(_entries) = raise NotImplementedError
      def check_effect!(_rule, _effect) = nil
      def check_entries!(_entries) = nil

      def collect(found)
        yield
      rescue Blocked => e
        found << e.diagnostic
      end

      def validate_token_map(token_map)
        raise ArgumentError, "#{label} token map must be an object with tokens and channels mappings" unless
          token_map.is_a?(Hash) && (token_map.keys - %w[tokens channels]).empty?

        %w[tokens channels].to_h do |group|
          entries = token_map.fetch(group, {})
          raise ArgumentError, "#{label} token map #{group} must be an object mapping names to #{label} #{token_names}" unless
            entries.is_a?(Hash) && entries.all? { |key, token| key.is_a?(String) && token.is_a?(String) && valid_token_name?(token) }

          [group, entries]
        end
      end

      def validate_spec!
        unsupported!("#{label} export requires UTF-8 input") unless @encoding == Encoding::UTF_8
        reject_runtime_overrides!
        if @options[:reject] || (@parsed.respond_to?(:uses_reject) && @parsed.uses_reject)
          rejected_rule = @parsed.rules.find { |rule| rule.respond_to?(:rejects) && rule.rejects }
          unsupported!("#{label} export cannot represent candidate rejection", rejected_rule&.span)
        end
        if (option = UNSUPPORTED_OPTIONS.find { |name| @options[name] })
          unsupported!("#{label} export cannot represent #{option}")
        end
        unsupported!("#{label} export cannot represent EOF actions") unless @parsed.config.fetch(:eof_rules, {}).empty?
      end

      def reject_runtime_overrides!
        lexer = ::Prism.parse(@parsed.source).value.breadth_first_search do |node|
          node.is_a?(::Prism::ClassNode) && node.superclass && node.location.start_offset <= @parsed.first_dsl_offset &&
            @parsed.first_dsl_offset < node.location.end_offset &&
            node.superclass.location.slice.delete(" ").delete_prefix("::") == "Flexr::Lexer"
        end
        override = lexer&.body&.breadth_first_search do |node|
          next false unless node.is_a?(::Prism::DefNode)

          if node.receiver
            Lexer.respond_to?(node.name, true)
          else
            Lexer.method_defined?(node.name) || Lexer.private_method_defined?(node.name)
          end
        end
        return unless override

        location = override.name_loc
        unsupported!("#{label} export cannot represent the overridden #{override.name} method", [location.start_offset, location.end_offset])
      end

      def ordered_rules
        rules = @parsed.rules
        @backend == :firstmatch ? rules : rules.sort_by { |rule| [-rule.priority, rule.index] }
      end

      def action_effect(rule)
        effect = Source::ActionEffects.for_rule(rule)
        unsupported!("#{label} export cannot represent an opaque rule action", rule.span) unless effect
        targets = effect.state_operations.filter_map { |operation| operation[1] }
        target = targets.find { |name| !@parsed.states.key?(name) }
        unsupported!("#{label} export cannot enter unknown state #{target.inspect}", rule.span) if target
        effect
      end

      # Rejects regexp features that ordered regexp engines cannot reproduce. Returns the parsed regexp.
      def regexp_ast(regexp, rule)
        unsupported!("#{label} export cannot represent this regexp encoding", rule.span) if
          ![Encoding::US_ASCII, @encoding].include?(regexp.encoding) || regexp.options.anybits?(::Regexp::NOENCODING)
        unsupported!("#{label} export cannot represent Flexr Unicode property matching", rule.span) if
          Regexp::Matcher.reference?(regexp, encoding: @encoding, unicode: @options[:unicode] == true)

        parser_options = { options: regexp.options, encoding: @encoding }
        if @options.key?(:max_backreference_expansion) &&
           Regexp::Parser.instance_method(:initialize).parameters.include?(%i[key max_backreference_expansion])
          parser_options[:max_backreference_expansion] = @options[:max_backreference_expansion]
        end
        ast = Regexp::Parser.new(regexp.source, **parser_options).parse
        unsupported!("#{label} export cannot represent this context-dependent regexp", rule.span) if
          Regexp::AST.contextual?(ast) || Regexp::AST.anchors(ast).any?
        ast
      end

      def active?(entry, state)
        active = entry.rule.states
        active.include?(state) || (@parsed.states.fetch(state).fetch(:inclusive) && active.include?(:initial))
      end

      def verify_order!(entries)
        states = @parsed.states.each_with_index.to_h do |(name, state), index|
          [name, IR::State.new(name: name, inclusive: state.fetch(:inclusive), id: index, location: state.fetch(:location))]
        end
        rules = entries.each_with_index.map do |entry, index|
          IR::Rule.new(index: index, patterns: [entry.projection], action: :skip, states: entry.rule.states, location: entry.rule.span)
        end
        projected_options = @options.except(:shortest_states)
        spec = IR::Spec.new(class_name: @parsed.class_name, backend: :firstmatch, token_kind: :array, encoding: @encoding,
                            options: projected_options, declared_tokens: [], states: states, rules: rules, eof_rules: {})
        projected = Automaton::Compiler.new(spec, retain_firstmatch_order: true).compile
        left = Source::SemanticDiff::Input.from_source(parsed: @parsed, compiled: @compiled, backend: @backend)
        right = Source::SemanticDiff::Input.new(compiled: projected, backend: :firstmatch, encoding: @encoding, options: projected_options,
                                               inclusive_states: left.inclusive_states,
                                               effects: rules.to_h { |rule| [rule.index, entries.fetch(rule.index).effect] })
        Source::SemanticDiff.new(left, right, limit: @options.fetch(:max_dfa_states, 100_000)).states.each do |state_result|
          result = state_result.result
          next if result.status == :equal

          report_difference!(state_result.state, result, entries)
        end
      end

      def report_difference!(state, result, entries)
        if result.input
          rule = if result.left
            @parsed.rules.fetch(result.left.rule_index)
          elsif result.right
            entries.fetch(result.right.rule_index).rule
          end
          unsupported!("#{label} rule selection differs in state #{state.inspect} for #{result.input.inspect} at byte #{result.offset}", rule&.span)
        end

        unsupported!("#{label} rule selection could not be verified in state #{state.inspect}", @parsed.states.fetch(state).fetch(:location),
                     note: result.reason)
      end

      def class_names
        names = @parsed.class_name.split("::").reject(&:empty?).map(&:strip)
        unsupported!("#{label} export requires an ASCII constant path for the lexer class") unless
          names.any? && names.all? { |name| CONSTANT_NAME.match?(name) }

        names
      end

      def mapped_token(effect, defaults, fallback)
        return fallback if effect.action == :skip

        channel = effect.channel.to_s
        token = effect.token.to_s
        found = [@token_map.fetch("channels"), @token_map.fetch("tokens")].zip([channel, token]).find { |map, key| map.key?(key) }
        return found.first.fetch(found.last) if found

        defaults.fetch(channel.upcase) { defaults.fetch(token.upcase, fallback) }
      end

      def unsupported!(message, location = nil, note: nil)
        location ||= @parsed.states.fetch(:initial).fetch(:location)
        raise Blocked, Diagnostics.error("FLEXR-E036", message, location: location, note: note)
      end
    end
  end
end
