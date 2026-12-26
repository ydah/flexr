# frozen_string_literal: true

require "json"
require_relative "line_target"

module Flexr
  module Export
    class TextMate < LineTarget
      SCOPE_NAME = /\A[A-Za-z0-9_+-]+(?:\.[A-Za-z0-9_+-]+)*\z/
      DEFAULT_SCOPES = {
        "IDENT" => "variable.other", "IDENTIFIER" => "variable.other", "NAME" => "variable.other",
        "KEYWORD" => "keyword.control", "STRING" => "string.quoted", "NUMBER" => "constant.numeric",
        "INTEGER" => "constant.numeric.integer", "FLOAT" => "constant.numeric.float", "COMMENT" => "comment",
        "OPERATOR" => "keyword.operator", "PUNCTUATION" => "punctuation", "DELIMITER" => "punctuation", "WHITESPACE" => nil
      }.freeze
      SEMANTICS = Semantics.new(
        description: "a TextMate grammar matches one line and its line feed at a time; at the current position the first " \
                     "pattern in order whose Oniguruma regexp matches wins, and a begin/end region continues on later " \
                     "lines until its end pattern matches",
        checks: %i[order lines]
      )
      private_constant :SCOPE_NAME, :DEFAULT_SCOPES, :SEMANTICS

      def name = "textmate"

      def semantics = SEMANTICS

      private

      def label = "TextMate"

      def token_names = "scope names"

      def dialect = :oniguruma

      def emitted_states = [:initial]

      def valid_token_name?(token) = SCOPE_NAME.match?(token)

      def check_end_of_document!(dfa, rule)
        witness = Lines.terminal_line_feed_witness(dfa)
        return unless witness

        unsupported!("TextMate adds a line feed at the end of the document, so this rule could highlight #{witness.chop.inspect} " \
                     "as a match for #{witness.inspect} even when the line feed is absent", rule.span,
                     note: "match the visible text and the line feed separately")
      end

      def check_effect!(rule, effect)
        return if effect.state_operations.empty?

        unsupported!("TextMate export cannot represent lexical state operations", rule.span,
                     note: "a TextMate grammar has no state stack; use the Monarch or Rouge export for stateful lexers")
      end

      def emit(entries)
        names = scope_names
        patterns = entries.select { |entry| active?(entry, :initial) }.map { |entry| pattern(entry) }
        grammar = {
          "name" => class_names.join("::"),
          "scopeName" => "source.#{names.join('.')}",
          "patterns" => [{ "include" => "#initial" }],
          "repository" => { "initial" => { "patterns" => patterns } }
        }
        JSON.pretty_generate(grammar) << "\n"
      end

      def pattern(entry)
        scope = mapped_token(entry.effect, DEFAULT_SCOPES, nil)
        return { "match" => source(entry), "name" => scope }.compact unless entry.region

        parts = region_parts(entry.region)
        result = { "begin" => entry.anchored(parts.fetch(:open)), "end" => parts.fetch(:close), "name" => scope }.compact
        result["patterns"] = [{ "match" => parts.fetch(:escape) }] if parts.fetch(:escape)
        result
      end
    end
  end
end
