# frozen_string_literal: true

require_relative "../source/semantic_diff"
require_relative "action_code"
require_relative "guard"
require_relative "lines"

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
      # contains a line feed, so a line-based engine resumes the run on the next line. guard: the Guard for
      # characters where Flexr takes a longer match. line_start: the regexp began with `^`, which the other members
      # leave out. The engines keep `^` only where it is the first character of a pattern. ahead: lookaheads for the
      # context after the match, which the other members leave out too.
      Entry = Data.define(:rule, :effect, :projection, :source, :region, :run, :guard, :line_start, :ahead) do
        def initialize(region: nil, run: nil, guard: nil, line_start: false, ahead: [], **) = super

        def anchored(source) = line_start ? "^(?:#{source})" : source

        def in_context(source, writer)
          anchored(ahead.empty? ? source : "(?:#{source})#{ahead.map { |node| writer.lookahead(node) }.join}")
        end
      end
      UNSUPPORTED_OPTIONS = %i[allow_empty_match indentation keyword_tables input_stack delegation dynamic_delimiters].freeze
      CONSTANT_NAME = /\A[A-Z][A-Za-z0-9_]*\z/
      LITERAL = /\A(?:[^\\\[\](){}.*+?|^$]|\\\W)+\z/
      private_constant :UNSUPPORTED_OPTIONS, :CONSTANT_NAME, :LITERAL

      class Blocked < StandardError
        attr_reader :diagnostic

        def initialize(diagnostic)
          @diagnostic = diagnostic
          super(diagnostic.message)
        end
      end
      private_constant :Blocked

      def initialize(parsed, compiled:, backend:, token_map: {}, limit: 100_000, keyword_types: [], allow_unclosed: false)
        @parsed = parsed
        @compiled = compiled
        @action_code = ActionCode.new(parsed)
        @backend = backend.to_sym
        @encoding = parsed.config.fetch(:encoding)
        @options = parsed.config.fetch(:options, {}).merge(max_dfa_states: limit)
        @token_map = validate_token_map(token_map)
        @keyword_types = keyword_types
        @allow_unclosed = allow_unclosed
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
              rule.after_token || rule.not_after_token
            effect = action_effect(rule)
            check_effect!(rule, effect)
            entries.concat(rule.patterns.flat_map { |pattern| pattern_entries(rule, pattern, effect) })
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
      # regexp: the pattern as written, or nil when `ast` is only a part of it.
      def entry(_rule, _ast, _effect, _regexp) = raise NotImplementedError
      def emit(_entries) = raise NotImplementedError
      def check_effect!(_rule, _effect) = nil
      def check_ahead!(_entry, _lookaheads) = nil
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
        if @options[:reject] || @parsed.uses_reject
          rejected_rule = @parsed.rules.find(&:rejects)
          unsupported!("#{label} export cannot represent candidate rejection", rejected_rule&.span)
        end
        if (option = UNSUPPORTED_OPTIONS.find { |name| @options[name] })
          unsupported!("#{label} export cannot represent #{option}")
        end
        # At the end of the input, there is no text to highlight unless an action adds input.
        unsupported!("#{label} export cannot represent pushed input") if @parsed.uses_input_stack
      end

      def reject_runtime_overrides!
        @parsed.rule_file.overrides.each do |name, span|
          next if name == :initialize && @action_code.plain_initializer?

          unsupported!("#{label} export cannot represent the overridden #{name} method", span)
        end
      end

      def ordered_rules
        rules = @parsed.rules
        @backend == :firstmatch ? rules : rules.sort_by { |rule| [-rule.priority, rule.index] }
      end

      def action_effect(rule)
        effect = @action_code.effect(rule)
        unless effect
          unsupported!("#{label} export cannot represent an opaque rule action", rule.span,
                       note: "the exporter cannot follow #{@action_code.obstacle(rule)[/.*/].inspect}; " \
                             "write emit, skip, and state changes as statements of their own")
        end
        targets = effect.state_operations.filter_map { |operation| operation[1] }
        target = targets.find { |name| !@parsed.states.key?(name) }
        unsupported!("#{label} export cannot enter unknown state #{target.inspect}", rule.span) if target
        effect
      end

      def pattern_entries(rule, pattern, effect)
        regexp = plain_regexp(pattern, rule)
        parts = contexts(regexp_ast(regexp, rule), rule)
        parts.flat_map do |line_start, ast, ahead|
          lookaheads = RegexpSource.lookaheads(ast, *ahead)
          whole = parts.one? && !line_start && ahead.empty?
          [*entry(rule, ast, effect, (regexp if whole))].map do |entry|
            entry.with(line_start: line_start, ahead: ahead).tap { |complete| check_ahead!(complete, lookaheads) if lookaheads.any? }
          end
        end
      end

      def plain_regexp(pattern, rule)
        unsupported!("#{label} export cannot represent a lookbehind with variable length", rule.span) if pattern.is_a?(Pattern)
        pattern.is_a?(String) ? ::Regexp.new(::Regexp.escape(pattern)) : pattern
      end

      # Splits a leading `^` and the lookaheads after the match from a parsed regexp, or from each of its choices.
      def contexts(ast, rule)
        trailing = Regexp::AST::Lookahead.new(child: regexp_ast(plain_regexp(rule.trailing, rule), rule), negative: false) if rule.trailing
        choices = ast.is_a?(Regexp::AST::Alt) && (context?(ast) || RegexpSource.lookaheads(ast).any?) ? ast.children : [ast]
        choices.map do |choice|
          line_start, rest = line_start(choice)
          body, ahead = RegexpSource.split_ahead(rest)
          ahead += [trailing] if trailing
          unsupported!("#{label} export cannot represent this context-dependent regexp", rule.span) if
            [body, *ahead.map(&:child)].any? { |node| context?(node) }
          [line_start, body, ahead]
        end
      end

      # Whether the regexp has context other than lookaheads, which every engine can match inside a regexp.
      def context?(node)
        case node
        when Regexp::AST::Seq, Regexp::AST::Alt then node.children.any? { |child| context?(child) }
        when Regexp::AST::Repeat, Regexp::AST::NamedCapture, Regexp::AST::Lookahead then context?(node.child)
        else Regexp::AST.contextual?(node) || Regexp::AST.anchors(node).any?
        end
      end

      # Splits a leading `^` from a parsed regexp.
      def line_start(ast)
        first = ast.children.first if ast.is_a?(Regexp::AST::Seq)
        return [false, ast] unless first.is_a?(Regexp::AST::Anchor) && %i[bol line_start].include?(first.kind)

        rest = ast.children.drop(1)
        [true, rest.one? ? rest.first : Regexp::AST::Seq.new(children: rest, loc: ast.loc)]
      end

      def regexp_ast(regexp, rule)
        unsupported!("#{label} export cannot represent this regexp encoding", rule.span) if
          ![Encoding::US_ASCII, @encoding].include?(regexp.encoding) || regexp.options.anybits?(::Regexp::NOENCODING)
        ast = Regexp::Parser.new(regexp.source, options: regexp.options, encoding: @encoding, unicode: @options[:unicode] == true,
                                 **@options.slice(:max_backreference_expansion)).parse
        RegexpSource.end_lookaheads(onigmo.first_ending(ast))
      end

      def active?(entry, state)
        active = entry.rule.states
        active.include?(state) || (@parsed.states.fetch(state).fetch(:inclusive) && active.include?(:initial))
      end

      # Where an ordered engine takes a shorter match than Flexr, try the longer rule first, or guard the shorter rule
      # when it must stay first because it wins ties. Prove the order again after each step.
      def verify_order!(entries)
        found = []
        moved = {}
        while (state, result = order_difference(entries))
          found << [state, result, entries]
          repairs = wins_tie?(state, result, entries) ? %i[sort_choices guard_shorter move_longer] : %i[move_longer guard_shorter]
          entries = [*repairs, :split_choices].lazy.filter_map { |repair| send(repair, state, result, entries, moved) }.first ||
                    report_difference!(*unrepaired(found))
        end
        @entries = entries.freeze
      end

      # The first input that shows the two rules of the last difference, before any repair changed what it shows.
      def unrepaired(found)
        return found.last unless found.last[1].input

        pairs = found.map do |_state, result, entries|
          [result.left&.rule_index, result.right && entries.fetch(result.right.rule_index).rule.index].compact.sort
        end
        found.fetch(pairs.index { |pair| (pairs.last - pair).empty? })
      end

      # Whether the rule that the ordered engine takes also matches a whole string that the longer rule matches.
      def wins_tie?(state, result, entries)
        return true unless result.left && result.right

        shorter = entries.fetch(result.right.rule_index).rule.index
        @compiled.machines.fetch(state).dfa.accepts.any? do |labels|
          won, lost = [shorter, result.left.rule_index].map { |index| labels.index { |label| label.rule_index == index } }
          won && lost && won <= lost
        end
      end

      def sort_choices(_state, result, entries, _moved)
        return unless result.input && result.left && result.right

        position = result.right.rule_index
        entry = entries.fetch(position)
        return if entry.region || entry.rule.index != result.left.rule_index

        ast = regexp_ast(entry.projection, entry.rule)
        sorted = RegexpSource.longest_first(ast)
        entries.each_with_index.map { |other, index| index == position ? rewritten(entry, sorted) : other } unless sorted == ast
      rescue RegexpSource::Unrenderable, Blocked
        nil
      end

      # One lookahead can be wrong for some choices of a regexp, as in `0|[1-9][0-9]*` before `(0|[1-9][0-9]*)(\.[0-9]+)?`.
      # Write each choice as a pattern of its own and find its lookahead again.
      def split_choices(_state, result, entries, _moved)
        rules = [result.left&.rule_index, result.right && entries.fetch(result.right.rule_index).rule.index]
        position = entries.index { |entry| entry.guard && rules.include?(entry.rule.index) } or return
        entry = entries.fetch(position)
        choices = RegexpSource.choices(regexp_ast(entry.projection, entry.rule))
        return if choices.one?

        [*entries.first(position), *choices.map { |choice| rewritten(entry, choice).with(guard: nil) }, *entries.drop(position + 1)]
      rescue RegexpSource::Unrenderable, Blocked
        nil
      end

      def onigmo = @onigmo ||= RegexpSource.new(:onigmo)

      # A regexp with the region's language. The body excludes the delimiter, so leftmost-first and longest match agree.
      def region_projection(region)
        open = onigmo.literal(region.open)
        close = region_close(region, onigmo)
        escape = region.escape && "#{onigmo.literal(region.escape)}#{onigmo.set(region.escaped)}|"
        return "#{open}(?:#{escape}#{onigmo.set(region.body)})*#{close}" if region.body

        others = region.escape ? RegexpSource.complement([[region.escape.ord, region.escape.ord]]) : RegexpSource::ANY
        "#{open}(?:#{escape}(?!#{onigmo.literal(region.close)})#{onigmo.set(others)})*#{close}"
      end

      def region_close(region, writer)
        close = writer.literal(region.close)
        region.tails.empty? ? close : "#{close}#{writer.group(region.tails.map { |tail| writer.literal(tail) }.join('|'))}?"
      end

      def rewritten(entry, ast) = entry.with(projection: ::Regexp.new(onigmo.render(ast)))

      def guard_shorter(state, result, entries, _moved)
        index, guard = next_guard(state, result, entries)
        return unless guard

        keywords = result.right ? keyword_guards(state, result, entries) : {}
        entries.each_with_index.map { |entry, position| entry.with(guard: position == index ? guard : keywords.fetch(position, entry.guard)) }
      end

      # Each proof finds one keyword that the longer rule also matches. Guard the other ones in the same step.
      def keyword_guards(state, result, entries)
        dfa = @compiled.machines.fetch(state).dfa
        context = result.input.byteslice(0, result.offset)
        last = entries.index { |entry| entry.rule.index == result.left.rule_index }
        entries.first(last).each_with_index.with_object({}) do |(entry, position), guards|
          next unless guardable?(entry) && active?(entry, state) && (word = literal(entry.projection))
          next unless Automaton::KeywordTables.full_acceptances(dfa, word).any? { |label| label.rule_index == result.left.rule_index }

          guard = extended_guard(entry, dfa, context + word, context.bytesize, word.bytesize, continuation(result))
          guards[position] = guard if guard
        end
      end

      def literal(regexp)
        regexp.source.gsub(/\\(\W)/, '\1') if LITERAL.match?(regexp.source) && !regexp.options.anybits?(::Regexp::IGNORECASE | ::Regexp::EXTENDED)
      end

      # Each pair of rules moves only once, so the repair ends.
      def move_longer(_state, result, entries, moved)
        return unless result.input && result.left && result.right

        position = result.right.rule_index
        pair = [result.left.rule_index, entries.fetch(position).rule.index]
        longer, rest = entries.drop(position).partition { |entry| entry.rule.index == pair.first }
        return if pair.uniq.one? || longer.empty? || moved[pair] || moved[pair.reverse]

        moved[pair] = true
        [*entries.first(position), *longer, *rest]
      end

      def next_guard(state, result, entries)
        left = result.left
        right = result.right
        return unless result.input && left

        matched = ->(match) { result.input.byteslice(result.offset, match.length) }
        position = entries.index { |entry| entry.rule.index == left.rule_index }
        guard = entries.fetch(position).guard
        return [position, guard.with(folds: true)] if guard && !guard.folds && Guard.fold?(matched.call(left))
        return unless right && right.length < left.length && guardable?(entries.fetch(right.rule_index))

        guard = extended_guard(entries.fetch(right.rule_index), @compiled.machines.fetch(state).dfa, result.input, result.offset,
                               right.length, continuation(result))
        [right.rule_index, guard] if guard
      end

      def extended_guard(entry, ...) = Guard.extend(entry.guard, ...)

      def continuation(result) = result.input.byteslice(result.offset, result.left.length).byteslice(result.right.length..).to_s

      def guardable?(entry) = !entry.region && !entry.run

      def guarded(entry, writer) = entry.guard.render(regexp_ast(entry.projection, entry.rule), writer)

      def ordered_projection(entry)
        return entry.projection unless entry.guard || entry.line_start || entry.ahead.any?

        source = entry.guard ? guarded(entry, onigmo) : entry.projection.source
        ::Regexp.new(entry.in_context(source, onigmo), entry.guard ? 0 : entry.projection.options)
      rescue RegexpSource::Unrenderable => e
        unsupported!("#{label} export cannot represent #{e.message} in this regexp", entry.rule.span)
      end

      # Returns the first state and difference, or nil when every state is proven equal.
      def order_difference(entries)
        states = @parsed.states.each_with_index.to_h do |(name, state), index|
          [name, IR::State.new(name: name, inclusive: state.fetch(:inclusive), id: index, location: state.fetch(:location))]
        end
        rules = entries.each_with_index.map do |entry, index|
          IR::Rule.new(index: index, patterns: [ordered_projection(entry)], action: :skip, states: entry.rule.states, location: entry.rule.span)
        end
        projected_options = @options.except(:shortest_states)
        spec = IR::Spec.new(class_name: @parsed.class_name, backend: :firstmatch, token_kind: :array, encoding: @encoding,
                            options: projected_options, declared_tokens: [], states: states, rules: rules, eof_rules: {})
        projected = Automaton::Compiler.new(spec, retain_firstmatch_order: true).compile(lazy: true)
        left = Source::SemanticDiff::Input.from_source(parsed: @parsed, compiled: @compiled, backend: @backend,
                                                     effects: @parsed.rules.to_h { |rule| [rule.index, @action_code.effect(rule)] })
        right = Source::SemanticDiff::Input.new(compiled: projected, backend: :firstmatch, encoding: @encoding, options: projected_options,
                                               inclusive_states: left.inclusive_states,
                                               effects: rules.to_h { |rule| [rule.index, entries.fetch(rule.index).effect] })
        diff = Source::SemanticDiff.new(left, right, limit: @options.fetch(:max_dfa_states, 100_000))
        found = (@compiled.states | projected.states).lazy.flat_map { |name| diff.states([name]) }
          .find { |state_result| state_result.result.status != :equal }
        [found.state, found.result] if found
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
                     note: result.reason == "search limit reached" ? "#{result.reason}; raise --max-dfa-states" : result.reason)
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

        token = "KEYWORD" if @keyword_types.include?(effect.token)
        defaults.fetch(channel.upcase) { defaults.fetch(token.upcase, fallback) }
      end

      def unsupported!(message, location = nil, note: nil)
        location ||= @parsed.states.fetch(:initial).fetch(:location)
        raise Blocked, Diagnostics.error("FLEXR-E036", message, location: location, note: note)
      end
    end
  end
end
