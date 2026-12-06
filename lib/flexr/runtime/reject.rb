# frozen_string_literal: true

module Flexr
  module Runtime
    class RejectError < LexError
      CODE = "FLEXR-E013"

      attr_reader :code

      def initialize(message, help:, filename: nil, byte_pos: nil, line: nil, text: nil)
        @code = CODE
        diagnostic = Diagnostics.error(CODE, message, location: byte_pos && [byte_pos, byte_pos], help: help)
        super(message, filename: filename, byte_pos: byte_pos, line: line, text: text, diagnostic: diagnostic)
      end
    end

    class RejectLimitError < ResourceLimitError
      def initialize(limit:, **context)
        super("FLEXR-E013", "reject! candidates exceed max_reject_candidates (#{limit})",
              help: "raise max_reject_candidates or reject shorter matches", **context)
      end
    end

    # A lexer reaches this only when no action visibly calls reject! and
    # option :reject is absent, such as through a helper method.
    def reject!
      diagnostic = Diagnostics.error(
        "FLEXR-E013", "reject! is not enabled for this lexer", location: [@position, @position],
        help: "add option :reject when an action reaches reject! through another method"
      )
      raise CompileError.new(diagnostic.message, diagnostic: diagnostic, filename: @filename, byte_pos: @position)
    end

    # reject! abandons the current match while its action has not yet changed
    # the lexer, then runs the next candidate from the same start. Candidates
    # rank by total match length, then priority, then rule order, as longest
    # match does. Each runs at most once, and none extends past the rejected
    # match. After the last candidate the start byte is unmatched.
    module Reject
      # Candidates one rejected match may rank before the lexer raises
      # RejectLimitError. docs/perf-log.md records the measurement.
      DEFAULT_MAX_CANDIDATES = 4096

      Candidate = Struct.new(:rule, :pattern_index, :end_pos, :total_end_pos, keyword_init: true) do
        def rank = [-total_end_pos, -rule.priority, rule.index, -end_pos]
      end

      def self.included(base)
        super
        base.extend(Opaque)
      end

      def self.calls_reject?(action)
        return false unless action.is_a?(Proc) && defined?(RubyVM::InstructionSequence)

        iseq = RubyVM::InstructionSequence.of(action)
        !iseq.nil? && mentions?(iseq.to_a)
      end

      def self.mentions?(node)
        case node
        when Array then node.any? { |child| mentions?(child) }
        when Hash then node.each_value.any? { |child| mentions?(child) }
        else node == :reject!
        end
      end

      def self.validate!(config, rules)
        return unless config.backend == :firstmatch

        rule = rules.find { |candidate| calls_reject?(candidate.action) }
        diagnostic = Diagnostics.error(
          "FLEXR-E013", "reject! requires a longest-match backend", location: rule&.location,
          help: "use backend :table, :direct, or :auto; firstmatch has no ranked candidates to retry"
        )
        raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
      end

      # Inclusive states also run the rules declared for :initial.
      def self.states(rules, states)
        inclusive = states.each_value.filter_map { |state| state.name if state.inclusive }
        rules.flat_map { |rule| rule.states.include?(:initial) ? rule.states | inclusive : rule.states }.uniq.freeze
      end

      module Candidates
        # Replays the state's DFA from the token start and ranks each eligible
        # (rule, end) acceptance up to bound, the rejected match's total end.
        # No lower-ranked candidate ends past it, so the replay reads no input
        # beyond the rejected match. The count stops at limit.
        def reject_candidates(position, bound, expected, limit)
          dfa = @compiled.machines.fetch(@lexer.state).dfa
          buffer = @lexer.buffer
          state = @lexer.__flexr_dfa_start(dfa, position, position)
          found = {}
          collect_reject_candidates(dfa, state, position, position, buffer, expected, found, limit) if
            @config.options[:allow_empty_match]
          cursor = position
          while cursor < bound && buffer.ensure_available?(cursor + 1)
            @lexer.consume_step!
            state = transition(dfa, state, buffer.getbyte(cursor))
            break unless state

            cursor += 1
            collect_reject_candidates(dfa, state, cursor, position, buffer, expected, found, limit)
          end
          found.values.sort_by!(&:rank)
        end

        def reject_bound(rule, end_pos)
          return end_pos unless rule.trailing

          end_pos + (trailing_length(rule, @lexer.buffer, end_pos) || 0)
        end

        private

        def collect_reject_candidates(dfa, state, cursor, position, buffer, expected, found, limit)
          return unless @lexer.utf8_boundary?(cursor)

          dfa.accepts[state].each do |acceptance|
            rule = @rules.fetch(acceptance.rule_index)
            next if found.key?([rule.index, cursor])
            next if acceptance.bol_only && !@lexer.beginning_of_line?
            next if expected && !expected_rule?(rule, expected, buffer, position, cursor)
            next unless acceptance.valid_end_at?(buffer, cursor, @lexer, rule)

            trailing = trailing_length(rule, buffer, cursor)
            next if rule.trailing && trailing.nil?

            @lexer.__flexr_reject_limit! if found.size >= limit
            found[[rule.index, cursor]] = Candidate.new(rule: rule, pattern_index: acceptance.pattern_index,
                                                        end_pos: cursor, total_end_pos: cursor + (trailing || 0))
          end
        end
      end

      module Specification
        def rule(*arguments, **options, &action)
          super.tap { __flexr_enable_reject! if Reject.calls_reject?(action) }
        end

        def on_eof(&action)
          super.tap { __flexr_enable_reject! if Reject.calls_reject?(action) }
        end

        def option(*values, **options)
          super.tap { __flexr_enable_reject! if @__flexr_config.options[:reject] }
        end

        private

        # Including the module while declaring rules lets the first instance
        # accept max_reject_candidates:.
        def __flexr_enable_reject!
          __flexr_mutate! { include Reject }
        end

        def freeze_specification!
          if include?(Reject)
            options = @__flexr_config.options
            rejecting = @__flexr_rules.select { |rule| Reject.calls_reject?(rule.action) }
            Reject.validate!(@__flexr_config, rejecting)
            # option :reject cannot tell which states reach reject!, so it enables all of them.
            options[:reject_states] ||= Reject.states(rejecting, @__flexr_states) unless options[:reject]
            options[:reject] = true
          end
          super
        end
      end
      DSL.prepend(Specification)

      module RuleSets
        def use(rule_set)
          super.tap { __flexr_enable_reject! if @__flexr_rules.any? { |rule| Reject.calls_reject?(rule.action) } }
        end
      end
      Rules::Use.prepend(RuleSets) if defined?(Rules::Use)

      # Incremental and parallel scanning cannot predict which candidate a
      # rejecting action selects, so they treat its actions as opaque.
      module Opaque
        def incremental(input, **options)
          super(input, **options.merge(pure_actions: false))
        end
      end

      def initialize(input, max_reject_candidates: DEFAULT_MAX_CANDIDATES, **)
        raise ArgumentError, "max_reject_candidates must be non-negative" if max_reject_candidates.to_i.negative?

        super(input, **)
        @max_reject_candidates = max_reject_candidates.to_i
        states = self.class.__flexr_config.options[:reject_states]
        @__flexr_reject_states = states&.to_h { |state| [state, true] }
      end

      attr_reader :max_reject_candidates

      # Each effect is recorded while an action can still reject.
      def emit(...) = __flexr_record_effect(:emit) || super
      def echo(...) = __flexr_record_effect(:echo) || super
      def error!(...) = __flexr_record_effect(:error!) || super
      def push(...) = __flexr_record_effect(:push) || super
      def push_state(...) = __flexr_record_effect(:push_state) || super
      def pop(...) = __flexr_record_effect(:pop) || super
      def pop_state(...) = __flexr_record_effect(:pop_state) || super
      def begin_state(...) = __flexr_record_effect(:begin_state) || super
      def less(...) = __flexr_record_effect(:less) || super
      def more(...) = __flexr_record_effect(:more) || super
      def push_input(...) = __flexr_record_effect(:push_input) || super
      def delegate(...) = __flexr_record_effect(:delegate) || super
      def scan_until(...) = __flexr_record_effect(:scan_until) || super
      def scan_until_line(...) = __flexr_record_effect(:scan_until_line) || super

      def state=(name)
        __flexr_record_effect(:state=)
        super
      end

      def next_token(expect: nil)
        previous = @__flexr_reject_expect
        @__flexr_reject_expect = expect
        super
      ensure
        @__flexr_reject_expect = previous
      end

      def reject!
        unless @__flexr_reject_attempt
          if @active_rule
            diagnostic = Diagnostics.error(
              "FLEXR-E013", "reject! is not enabled in state #{@state.inspect}", location: [@position, @position],
              help: "add option :reject when an action reaches reject! through another method"
            )
            raise CompileError.new(diagnostic.message, diagnostic: diagnostic, filename: @filename, byte_pos: @position)
          end
          raise RejectError.new("reject! can only be called from a rule action", byte_pos: @position,
                                help: "call reject! from the action of the rule that matched", filename: @filename)
        end
        raise @__flexr_reject_error if @__flexr_reject_error
        raise(@__flexr_reject_error = __flexr_reject_after(@__flexr_reject_effect)) if @__flexr_reject_effect
        if self.class.__flexr_config.options[:shortest_states]&.include?(@state)
          raise RejectError.new("reject! is not supported in match: :shortest states", filename: @filename,
                                byte_pos: @match_start, help: "move the rule to a longest-match state")
        end

        @__flexr_rejecting = true
        throw @__flexr_reject_tag
      end

      def __flexr_reject_limit!
        raise RejectLimitError.new(limit: @max_reject_candidates, filename: @filename, byte_pos: @match_start,
                                   line: @text_line, rule: @active_rule)
      end

      private

      # An effect after a failed reject! raises the same error again, so an
      # action that rescues it still stops the lexer. An effect while reject!
      # unwinds the action, such as in an ensure clause, also stops it.
      def __flexr_record_effect(name)
        return unless @__flexr_reject_attempt
        raise @__flexr_reject_error if @__flexr_reject_error
        raise(@__flexr_reject_error = __flexr_reject_after(name, after_reject: true)) if @__flexr_rejecting

        @__flexr_reject_effect ||= name
        nil
      end

      def __flexr_reject_after(effect, after_reject: false)
        RejectAfterEffectError.new(effect, after_reject: after_reject, filename: @filename, byte_pos: @match_start,
                                   line: @text_line, text: text)
      end

      def execute(rule)
        return super unless @__flexr_reject_states.nil? || @__flexr_reject_states[@state]

        begin
          @__flexr_reject_tag ||= Object.new.freeze
          entry_capture = @capture_match
          candidates = index = nil
          loop do
            @__flexr_reject_effect = @__flexr_reject_error = nil
            @__flexr_rejecting = false
            @__flexr_reject_attempt = true
            rejected = true
            catch(@__flexr_reject_tag) do
              super(rule)
              rejected = false
            end
            raise @__flexr_reject_error if @__flexr_reject_error

            unless rejected
              # execute_with_captures finishes delegation only for a first match with captures.
              finish_delegation if candidates && entry_capture.nil? && @__flexr_delegation_end
              return
            end

            @__flexr_reject_attempt = false
            candidates ||= __flexr_reject_candidates(rule)
            index = index ? index + 1 : __flexr_reject_index(candidates, rule)
            candidate = candidates[index]
            return __flexr_reject_exhausted unless candidate

            rule = __flexr_select_candidate(candidate, entry_capture)
          end
        ensure
          @__flexr_reject_attempt = @__flexr_rejecting = false
          @__flexr_reject_effect = @__flexr_reject_error = nil
          if entry_capture.nil? && candidates
            @capture_match = @captures = @capture_data = @capture_following_lf = nil
            @__flexr_delegation_tokens = @__flexr_delegation_end = nil
          end
        end
      end

      def __flexr_reject_candidates(rule)
        expect = @__flexr_reject_expect
        expected = if expect.nil?
          @__flexr_parser_context&.expected
        else
          Configuration.expected_tokens!(expect).to_h { |type| [type, true] }
        end
        interpreter = (@interpreter ||= Interpreter.new(self))
        interpreter.extend(Candidates) unless interpreter.is_a?(Candidates)
        bound = interpreter.reject_bound(rule, @match_end)
        interpreter.reject_candidates(@match_start, bound, expected, @max_reject_candidates)
      end

      # The rejected match is the best candidate; scanning paths that rank it
      # differently still continue below its rank.
      def __flexr_reject_index(candidates, rule)
        found = candidates.index { |candidate| candidate.rule.equal?(rule) && candidate.end_pos == @match_end }
        return found + 1 if found

        rank = Candidate.new(rule: rule, end_pos: @match_end, total_end_pos: @match_end).rank
        candidates.index { |candidate| (candidate.rank <=> rank).positive? } || candidates.length
      end

      def __flexr_select_candidate(candidate, entry_capture)
        rule = candidate.rule
        @position = @match_end = candidate.end_pos
        @matched = nil
        @active_rule = rule
        capture = rule.capture_patterns&.[](candidate.pattern_index)
        if capture || entry_capture || @capture_match
          @capture_match = capture && Match.new(rule: rule, start_pos: @match_start, end_pos: candidate.end_pos,
                                                total_end_pos: candidate.total_end_pos, capture: capture)
          @captures = @capture_data = nil
          @capture_following_lf = capture.is_a?(Array) && @buffer.getbyte(candidate.end_pos) == 0x0a
        end
        rule
      end

      # The start byte is unmatched. Its handler advances the location, so the
      # caller sees an empty match and does not advance it again.
      def __flexr_reject_exhausted
        @position = @match_end = @match_start
        @matched = nil
        token = handle_unmatched_byte
        @match_start = @match_end
        @pending = token
      end
    end
  end

  # reject! ran after the action changed the lexer, or the action changed the
  # lexer while reject! was abandoning it. The change is already visible, so
  # no other candidate runs.
  class RejectAfterEffectError < Runtime::RejectError
    attr_reader :effect

    def initialize(effect, after_reject: false, **context)
      @effect = effect
      message = after_reject ? "#{effect} after reject!" : "reject! after #{effect}"
      super(message, help: "call reject! before the action emits a token, changes state, adjusts the match, " \
                           "switches input, or delegates", **context)
    end
  end
end
