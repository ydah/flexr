# frozen_string_literal: true

require_relative "target"

module Flexr
  module Export
    class Rouge < Target
      TOKEN_NAME = /\A[A-Z][A-Za-z0-9]*(?:\.[A-Z][A-Za-z0-9]*)*\z/
      DEFAULT_TOKENS = {
        "IDENT" => "Name", "IDENTIFIER" => "Name", "NAME" => "Name", "KEYWORD" => "Keyword",
        "STRING" => "Literal.String", "NUMBER" => "Literal.Number", "INTEGER" => "Literal.Number.Integer",
        "FLOAT" => "Literal.Number.Float", "COMMENT" => "Comment", "OPERATOR" => "Operator",
        "PUNCTUATION" => "Punctuation", "DELIMITER" => "Punctuation", "WHITESPACE" => "Text.Whitespace"
      }.freeze
      SEMANTICS = Semantics.new(
        description: "Rouge::RegexLexer tries a state's rules in order; the first Onigmo regexp that matches at the " \
                     "current position wins, with Onigmo's leftmost-first choice inside the regexp",
        checks: %i[order]
      )
      private_constant :TOKEN_NAME, :DEFAULT_TOKENS, :SEMANTICS

      def name = "rouge"

      def semantics = SEMANTICS

      private

      def label = "Rouge"

      def token_names = "token names"

      def valid_token_name?(token) = TOKEN_NAME.match?(token)

      def entry(rule, pattern, effect)
        unsupported!("Rouge export cannot represent a lookbehind with variable length", rule.span) if pattern.is_a?(Pattern)
        regexp = pattern.is_a?(String) ? ::Regexp.new(::Regexp.escape(pattern)) : pattern
        line_start, ast = line_start(regexp_ast(regexp, rule))
        return RegexpSource.choices(ast).map { |choice| choice_entry(rule, choice, effect, line_start) } if Regexp::AST.absence?(ast)

        # Ruby's /i can fold one character to several, but Flexr folds one to one. Explicit sets keep Flexr's meaning.
        # So do they for Unicode properties.
        regexp = ::Regexp.new(onigmo.render(ast)) if
          line_start || Regexp::AST.lazy_lowering(ast) || regexp.casefold? || regexp.source.match?(/\(\?[mx]*i/) ||
          Regexp::Matcher.reference?(regexp, encoding: @encoding, unicode: @options[:unicode] == true)
        Entry.new(rule: rule, effect: effect, projection: regexp, source: nil, line_start: line_start)
      rescue RegexpSource::Unrenderable => e
        unsupported!("Rouge export cannot represent #{e.message} in this regexp", rule.span)
      end

      def choice_entry(rule, ast, effect, line_start)
        region = Lines.regexp_region(ast) if Regexp::AST.absence?(ast)
        projection = ::Regexp.new(region ? region_projection(region) : onigmo.render(ast))
        Entry.new(rule: rule, effect: effect, projection: projection, source: nil, region: region, line_start: line_start)
      end

      def emit(entries)
        names = class_names
        names[-1] = "#{names.last}RougeLexer"
        class_name = names.join("::")
        lines = [%(require "rouge"), ""]
        (1...names.length).each do |size|
          namespace = names.first(size).join("::")
          lines.push("unless defined?(#{namespace})", "  module #{namespace}", "  end", "end", "")
        end
        lines << "class #{class_name} < ::Rouge::RegexLexer"
        @parsed.states.each_key do |state|
          lines << "  state #{state_name(state).inspect} do"
          entries.each { |entry| lines.concat(rule_source(entry, "    ")) if active?(entry, state) }
          lines << "  end"
        end
        lines << "end"
        lines.join("\n") << "\n"
      end

      def rule_source(entry, indent)
        projection = ordered_projection(entry)
        pattern = "::Regexp.new(#{projection.source.dump}, #{projection.options})"
        name = mapped_token(entry.effect, DEFAULT_TOKENS, "Text")
        token = "(::Rouge::Token[#{name.dump}] || raise(ArgumentError, #{"unknown Rouge token #{name}".dump}))"
        return ["#{indent}rule #{pattern}, #{token}"] if entry.effect.state_operations.empty?

        lines = ["#{indent}rule #{pattern} do", "#{indent}  token #{token}"]
        entry.effect.state_operations.each do |operation, target|
          case operation
          when :push then lines << "#{indent}  push #{state_name(target).inspect}"
          when :pop then lines << "#{indent}  stack.length > 1 ? pop! : reset_stack"
          when :begin_state then lines << "#{indent}  goto #{state_name(target).inspect}"
          end
        end
        lines << "#{indent}end"
      end

      def state_name(name)
        name == :initial ? :root : :"flexr_#{name}"
      end
    end
  end
end
