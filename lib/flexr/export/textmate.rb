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
                     "lines until its end pattern matches; a lexer state is a region whose end pattern leaves the state",
        checks: %i[order lines]
      )
      private_constant :SCOPE_NAME, :DEFAULT_SCOPES, :SEMANTICS

      def name = "textmate"

      def semantics = SEMANTICS

      private

      def label = "TextMate"

      def token_names = "scope names"

      def dialect = :oniguruma

      def final_line_feed? = true

      def valid_token_name?(token) = SCOPE_NAME.match?(token)

      def check_end_of_document!(dfa, rule)
        witness = Lines.terminal_line_feed_witness(dfa)
        return unless witness

        unsupported!("TextMate adds a line feed at the end of the document, so this rule could highlight #{witness.chop.inspect} " \
                     "as a match for #{witness.inspect} even when the line feed is absent", rule.span,
                     note: "match the visible text and the line feed separately")
      end

      def check_effect!(rule, effect)
        return if effect.state_operations.length <= 1

        unsupported!("TextMate patterns can perform only one state operation", rule.span)
      end

      # A region always returns to the state that it was entered from. `begin_state` does so only from :initial to a state
      # and back, where the state stack is empty.
      def check_entries!(entries)
        operations = emitted_states.flat_map do |state|
          entries.filter_map { |entry| [state, *entry.effect.state_operations.first, entry] if active?(entry, state) && entry.effect.state_operations.any? }
        end
        pushed = operations.filter_map { |_, operation, target| target if operation == :push }
        operations.each do |state, operation, target, entry|
          next if operation != :begin_state || state == target
          next if state == :initial ? !pushed.include?(:initial) : target == :initial && !pushed.include?(state)

          unsupported!("TextMate regions cannot represent the change from state #{state.inspect} to #{target.inspect}", entry.rule.span,
                       note: "enter a state with push and leave it with pop; use the Monarch or Rouge export for other state changes")
        end
      end

      # An engine tries the end pattern of a region before or after all other patterns.
      def verify_order!(entries)
        super
        return if end_positions?(@entries)

        states = region_states(@entries)
        leaving, others = @entries.partition { |entry| states.any? { |state| leaves?(entry, state) } }
        grouped = [leaving + others, others + leaving].any? do |order|
          super(order)
          end_positions?(@entries)
        rescue Blocked
          false
        end
        return if grouped

        unsupported!("TextMate tries the rules that leave a state together, but another rule must come between them", leaving.first.rule.span)
      end

      def end_positions?(entries) = region_states(entries).all? { |state| end_position(state, entries) }

      def region_states(entries) = entries.filter_map { |entry| region_state(entry) }.uniq

      def region_state(entry)
        operation, target = entry.effect.state_operations.first
        target if operation == :push || (operation == :begin_state && target != :initial)
      end

      def end_position(state, entries)
        leaving = entries.select { |entry| active?(entry, state) }.map { |entry| leaves?(entry, state) }
        return :first unless leaving.drop_while(&:itself).any?

        :last if !leaving.drop_while(&:!).include?(false) && state != :initial
      end

      def leaves?(entry, state)
        operation, target = entry.effect.state_operations.first
        active?(entry, state) && (operation == :pop || (operation == :begin_state && target == :initial && state != :initial))
      end

      def emit(entries)
        names = scope_names
        repository = emitted_states.to_h do |state|
          # A pop does nothing in :initial when the state stack is empty.
          active = entries.select { |entry| active?(entry, state) && (state == :initial || !leaves?(entry, state)) }
          [state.to_s, { "patterns" => active.map { |entry| pattern(entry, state) } }]
        end
        grammar = {
          "name" => class_names.join("::"),
          "scopeName" => "source.#{names.join('.')}",
          "patterns" => [{ "include" => "#initial" }],
          "repository" => repository
        }
        JSON.pretty_generate(grammar) << "\n"
      end

      def pattern(entry, state)
        scope = scope(entry)
        operation, target = entry.effect.state_operations.first
        return state_region(entry, target) if operation == :push || (operation == :begin_state && target != state)
        return { "match" => source(entry), "name" => scope }.compact unless entry.region

        parts = region_parts(entry.region)
        result = { "begin" => entry.anchored(parts.fetch(:open)), "end" => end_pattern(parts.fetch(:close)), "name" => scope }.compact
        result["patterns"] = [{ "match" => parts.fetch(:escape) }] if parts.fetch(:escape)
        result
      end

      def state_region(entry, state)
        leaving = @entries.select { |other| leaves?(other, state) }
        scopes = leaving.map { |other| scope(other) }
        shared = scopes.uniq.length == 1
        sources = leaving.map { |other| shared ? source(other) : "(#{source(other)})" }
        {
          "begin" => source(entry), "beginCaptures" => captures([scope(entry)], 0),
          "end" => leaving.empty? ? "(?!)" : end_pattern(sources.join("|")), "endCaptures" => shared ? captures(scopes.first(1), 0) : captures(scopes, 1),
          "applyEndPatternLast" => (1 if end_position(state, @entries) == :last), "patterns" => [{ "include" => "##{state}" }]
        }.compact
      end

      # vscode-textmate reads a backslash and a digit in an end pattern as a reference to the begin pattern, also in `\\1`.
      def end_pattern(source)
        return source unless source.match?(/\\\d/)

        source.gsub(/\\./) { |pair| pair == "\\\\" ? "\\x{5C}" : pair }
      end

      def captures(scopes, first)
        scopes.each.with_index(first).filter_map { |scope, index| [index.to_s, { "name" => scope }] if scope }.to_h.then { |all| all unless all.empty? }
      end

      def scope(entry) = mapped_token(entry.effect, DEFAULT_SCOPES, nil)
    end
  end
end
