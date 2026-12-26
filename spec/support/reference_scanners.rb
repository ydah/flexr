# frozen_string_literal: true

# Test oracle for the scan kernel. These are the hand-written scan loops that
# the kernel replaced, kept as plain Ruby like Automaton::ReferenceDFA. They
# run only in specs and never ship in a lexer.
module ReferenceScanners
  class Interpreter < Flexr::Runtime::Interpreter
    private

    def scan_fixed_source(machine, position, source)
      dfa = machine.dfa
      accepts = dfa.accepts
      transitions = dfa.transitions
      ec = dfa.ec
      direct = dfa.direct
      direct_nxt = direct&.fetch(:nxt)
      direct_classes = direct&.fetch(:classes)
      lazy = dfa.respond_to?(:backup_memo_states)
      memo_states = backup_memo_states_for(machine, lazy)

      state = dfa.start
      cursor = position
      winner = nil

      while (byte = source.getbyte(cursor))
        target = if direct_nxt
          class_id = ec[byte]
          value = direct_nxt[(state * direct_classes) + class_id]
          value >= 0 ? value : nil
        else
          transitions[state][ec[byte]]
        end
        unless target
          if lazy && target.nil?
            target = dfa.transition(state, byte)
            memo_states = backup_memo_states_for(machine, lazy)
          end
          break unless target
        end
        state = target

        cursor += 1
        acceptance = accepts[state].first
        unless acceptance
          next unless memo_states&.[](state)

          result = @lexer.__flexr_backup_suffix(dfa, memo_states, state, cursor, position)
          break if result == false
          next unless result

          state, cursor = result
          acceptance = accepts[state].first
        end

        winner = acceptance
        winner_end = cursor
      end
      return unless winner

      best = (@fast_match ||= Flexr::Runtime::Match.new)
      best.rule = @rules.fetch(winner.rule_index)
      best.start_pos = position
      best.end_pos = winner_end
      best.total_end_pos = winner_end
      best
    end

    def scan_with_conditions(machine, position, expected, simple: false)
      buffer = @lexer.buffer
      dfa = machine.dfa
      lazy = dfa.respond_to?(:backup_memo_states)
      push = buffer.push_source
      state = @lexer.__flexr_dfa_start(dfa, position)
      memo_states = backup_memo_states_for(machine, lazy)
      best = nil
      cursor = position
      tracker = @lexer.__send__(:__flexr_tagged_captures, dfa) if @lexer.respond_to?(:__flexr_tagged_captures, true)
      tags = tracker if tracker&.tracking?
      best = consider_acceptances(machine, state, cursor, position, buffer, best, expected, tags) if @config.options[:allow_empty_match]
      acceleration_regions = acceleration_regions_for(machine) if
        !simple && !expected && !lazy && acceleration_enabled?

      while buffer.ensure_available?(cursor + 1)
        if acceleration_regions && !memo_states&.[](state) && (region = acceleration_regions[state]) &&
            !@disabled_auto_acceleration&.key?(region)
          acceptance = dfa.accepts[state].first
          token_rule = acceptance&.rule_index
          accelerated_end = accelerate(region, buffer, cursor, token_rule: token_rule, token_start: position)
          if accelerated_end && accelerated_end > cursor
            tags&.advance_region(buffer, cursor, accelerated_end)
            cursor = accelerated_end
            best = consider_acceptances(machine, state, cursor, position, buffer, best, nil, tags)
            next
          end
        end

        byte = buffer.getbyte(cursor)
        @lexer.consume_step!
        state = transition(dfa, state, byte)
        break unless state
        memo_states = backup_memo_states_for(machine, lazy) if lazy

        tags&.advance(byte, cursor)
        cursor += 1
        acceptance = dfa.accepts[state].first
        ensure_token_size!(cursor, position, rule: acceptance&.rule_index)
        if !acceptance && memo_states&.[](state)
          result = @lexer.__flexr_backup_suffix(dfa, memo_states, state, cursor, position)
          break if result == false

          state, cursor = result if result
        end
        best = consider_acceptances(machine, state, cursor, position, buffer, best, expected, tags,
                                    check_boundary: !simple)
        next unless push && cursor == buffer.bytesize
        break if dfa.transitions.fetch(state).none?

        limit_push_refill(push, machine, cursor, best.end_pos) if simple && best
      end
      tracker ? tracker.finish(best, buffer) : best
    end

    def trailing_length(rule, buffer, position)
      return 0 unless rule.trailing

      dfa = rule.trailing_dfa || trailing_dfa(rule.trailing)
      state = @lexer.__flexr_dfa_start(dfa, position)
      cursor = position
      longest = 0 if trailing_accept?(dfa, state, buffer, cursor, position, rule)
      while buffer.ensure_available?(cursor + 1)
        state = dfa.transition(state, buffer.getbyte(cursor))
        break unless state

        cursor += 1
        @lexer.consume_step!
        size = cursor - position
        @lexer.ensure_lookahead_size!(size, rule: rule)
        longest = size if trailing_accept?(dfa, state, buffer, cursor, position, rule)
        break if buffer.push_source && cursor == buffer.bytesize && dfa.transitions.fetch(state).none?
      end
      longest
    end

    def consider_acceptances(machine, state, cursor, position, buffer, best, expected = nil, tags = nil, check_boundary: true)
      machine.dfa.accepts[state].each do |acceptance|
        candidate = @rules.fetch(acceptance.rule_index)
        next if acceptance.bol_only && !@lexer.beginning_of_line?
        next if check_boundary && !@lexer.utf8_boundary?(cursor)
        next if expected && !expected_rule?(candidate, expected, buffer, position, cursor)
        next unless acceptance.valid_end_at?(buffer, cursor, @lexer, candidate)

        trailing_size = trailing_length(candidate, buffer, cursor)
        next if candidate.trailing && trailing_size.nil?

        total_end = cursor + (trailing_size || 0)
        next if best && total_end < best.total_end_pos
        if best && total_end == best.total_end_pos
          next if candidate.loses_priority_tie?(best.rule)
          next if candidate.capture_patterns && candidate.equal?(best.rule) && cursor == best.end_pos
        end

        ensure_token_size!(cursor, position, rule: candidate)
        best = @match ||= Flexr::Runtime::Match.new
        best.rule = candidate
        best.start_pos = position
        best.end_pos = cursor
        best.total_end_pos = total_end
        best.capture = candidate.capture_patterns&.[](acceptance.pattern_index)
        tags&.remember(acceptance, cursor)
      end
      best
    end

    def scan_shortest(dfa, start, expected)
      buffer = @lexer.buffer
      cursor = start
      state = @lexer.__flexr_dfa_start(dfa, start)
      utf8 = @config.encoding == Encoding::UTF_8
      scalar = 0
      tracker = @lexer.__send__(:__flexr_tagged_captures, dfa) if @lexer.respond_to?(:__flexr_tagged_captures, true)
      tags = tracker if tracker&.tracking?

      loop do
        if scalar.zero? && (cursor > start || @config.options[:allow_empty_match])
          match = shortest_acceptance(dfa.accepts[state], cursor, start, buffer, expected, tracker)
          return match if match
        end
        return unless buffer.ensure_available?(cursor + 1)

        byte = buffer.getbyte(cursor)
        @lexer.consume_step!
        state = transition(dfa, state, byte)
        return unless state

        scalar = Flexr::Runtime::ShortestMatch::UTF8_ROWS[scalar][byte] if utf8
        return unless scalar

        tags&.advance(byte, cursor)
        cursor += 1
        ensure_token_size!(cursor, start, rule: dfa.accepts[state].first&.rule_index)
      end
    end

    def shortest_trailing_length(rule, buffer, start)
      return 0 unless rule.trailing
      return trailing_length(rule, buffer, start) if @config.encoding == Encoding::BINARY

      dfa = rule.trailing_dfa || trailing_dfa(rule.trailing)
      state = @lexer.__flexr_dfa_start(dfa, start)
      cursor = start
      scalar = 0
      longest = 0 if trailing_accept?(dfa, state, buffer, cursor, start, rule)
      while buffer.ensure_available?(cursor + 1)
        byte = buffer.getbyte(cursor)
        state = dfa.transition(state, byte)
        scalar = Flexr::Runtime::ShortestMatch::UTF8_ROWS[scalar][byte]
        break unless state && scalar

        cursor += 1
        @lexer.consume_step!
        size = cursor - start
        @lexer.ensure_lookahead_size!(size, rule: rule)
        longest = size if scalar.zero? && trailing_accept?(dfa, state, buffer, cursor, start, rule)
      end
      longest
    end

    def scan_tagged_trailing(machine, position, expected)
      dfa = machine.dfa
      buffer = @lexer.buffer
      state = @lexer.__flexr_dfa_start(dfa, position)
      tracker = @lexer.__send__(:__flexr_tagged_captures, dfa) if @lexer.respond_to?(:__flexr_tagged_captures, true)
      tags = tracker if tracker&.tracking?
      regions = acceleration_regions_for(machine) if !expected && acceleration_enabled?
      frontier = {}
      next_frontier = {}
      cursor = position
      best = nil
      snapshot = nil

      loop do
        if state && (cursor != position || @config.options[:allow_empty_match])
          each_body_acceptance(dfa.accepts[state], cursor, position, buffer, expected) do |acceptance, rule|
            if rule.trailing
              start_tagged_trailer(frontier, acceptance, rule, cursor, position, tags)
            elsif preferred_tagged_match?(best, rule, cursor, cursor)
              best = reusable_match(rule, position, cursor, cursor)
              best.capture = rule.capture_patterns&.[](acceptance.pattern_index)
              tags&.remember(acceptance, cursor)
            end
          end
        end
        frontier.each do |(_, trailer_state, _), boundary|
          next unless preferred_tagged_match?(best, boundary.rule, boundary.body_end, cursor)
          next unless trailing_accept?(boundary.dfa, trailer_state, buffer, cursor, boundary.body_end, boundary.rule)

          best = reusable_match(boundary.rule, position, boundary.body_end, cursor)
          best.capture = boundary.capture
          snapshot = boundary.snapshot
        end
        break if cursor >= buffer.bytesize

        if state && frontier.empty? && (region = regions&.[](state)) && !@disabled_auto_acceleration&.key?(region)
          ending = accelerate(region, buffer, cursor,
                              token_rule: dfa.accepts[state].first&.rule_index, token_start: position)
          if ending && ending > cursor
            tags&.advance_region(buffer, cursor, ending)
            cursor = ending
            next
          end
        end

        byte = buffer.getbyte(cursor)
        state = transition(dfa, state, byte) if state
        tags&.advance(byte, cursor) if state
        advance_tagged_trailers(frontier, next_frontier, byte)
        frontier, next_frontier = next_frontier, frontier
        break unless state || !frontier.empty?

        cursor += 1
      end

      return best unless tracker
      return tracker.finish(best, buffer) { snapshot } if best&.rule&.trailing

      tracker.finish(best, buffer)
    end

    def scan_firstmatch(_machine, position, expected)
      buffer = @lexer.buffer
      @rules.sort_by(&:index).each do |rule|
        next unless rule_active?(rule)
        next if expected && !expected_rule?(rule, expected, buffer, position)

        matches = rule.patterns.each_with_index.filter_map do |pattern, pattern_index|
          condition = rule.pattern_conditions.fetch(pattern_index)
          next if condition.bol_only && !@lexer.beginning_of_line?

          regexp = pattern.is_a?(::Regexp) ? pattern : ::Regexp.new(::Regexp.escape(pattern.to_s))
          context = rule.contextual_patterns&.[](pattern_index)
          literal = pattern.is_a?(String)
          match = if literal
            match_literal(regexp, pattern, buffer, position)
          elsif context && (!context.replay || !buffer.eof_loaded?)
            context.match(@lexer, rule, position)
          else
            streamed_match(regexp, buffer, position, reference: reference_pattern?(regexp), limit: :token, rule: rule)
          end
          next unless match && ((context && !context.replay) || match.begin(0).zero?)
          next if expected && !expected_rule?(rule, expected, buffer, position, position + match[0].bytesize)

          [match, condition, literal]
        end
        match, condition, literal = matches.max_by { |candidate| candidate[0][0].bytesize }
        next unless match

        end_position = position + match[0].bytesize
        next unless literal || @lexer.utf8_boundary?(end_position)
        next if condition.end_anchor && !condition.valid_end?(buffer.getbyte(end_position))

        trailing = trailing_length(rule, buffer, end_position)
        next if rule.trailing && trailing.nil?

        ensure_token_size!(end_position, position, rule: rule)
        result = reusable_match(rule, position, end_position, end_position + (trailing || 0))
        result.capture = rule.capture_patterns&.[](condition.pattern_index) && match
        return result
      end
      nil
    end
  end

  module BackupSuffix
    def __flexr_backup_suffix(dfa, memo_states, state, cursor, start)
      return if scan_steps_guarded?

      memo = @buffer.backup_memo(dfa)
      return unless memo

      text_start = @more_start || start
      limit = text_start + @max_token_size if @token_limit_required
      memo.discard_before(start)
      ending = memo.failed_end(state, cursor)
      return false if ending && (!limit || ending <= limit)

      source = @buffer.scan_source
      accepts = dfa.accepts
      memo.clear_attempt
      loop do
        memo.visit(state, cursor) if memo_states[state]
        byte = source ? source.getbyte(cursor) : @buffer.getbyte(cursor)
        break unless byte

        state = dfa.transition(state, byte)
        break unless state

        cursor += 1
        acceptance = accepts[state].first
        defer_token_size_check!(cursor - text_start, rule: acceptance&.rule_index) if limit && cursor > limit
        if acceptance
          memo.clear_attempt
          return [state, cursor]
        end

        next unless memo_states[state]

        ending = memo.failed_end(state, cursor)
        if ending && (!limit || ending <= limit)
          cursor = ending
          break
        end
      end
      memo.finish(cursor)
      false
    end

    private

    def clear_input_scanners
      super
      @interpreter = Interpreter.new(self)
    end
  end

  class Recognizer < Flexr::Recognizer
    private

    def walk(dfa, input, start, defer_acceptance: false)
      cursor = boundary = start
      bol = start.zero? || input.getbyte(start - 1) == 0x0a
      state = dfa.start_at(input, start, bol)
      accepts = dfa.accepts
      while state
        byte = input.getbyte(cursor)
        if cursor == boundary
          boundary = byte && scalar_end(input, cursor, byte)
          return if cursor == start && byte && !boundary

          row = accepts.fetch(state)
          if defer_acceptance
            unless row.empty?
              latest_acceptances = row
              latest_finish = cursor
            end
          else
            row.each do |acceptance|
              next if acceptance.bol_only && !bol
              next if acceptance.end_anchor && !acceptance.valid_end_at?(input, cursor)

              yield acceptance.rule_index, cursor
            end
          end
          break unless boundary
        end
        state = dfa.transition(state, byte)
        cursor += 1
      end
      latest_acceptances&.each { |acceptance| yield acceptance.rule_index, latest_finish }
    end
  end

  module_function

  # A lexer that scans every token with the reference loops.
  def lexer(klass, input, **)
    lexer = klass.new(input, **)
    lexer.singleton_class.prepend(BackupSuffix)
    lexer.instance_variable_set(:@generated_scanner, false)
    lexer.instance_variable_set(:@interpreter, Interpreter.new(lexer))
    lexer
  end

  def recognizer(klass, state: :initial)
    klass.recognizer(state: state)
    Recognizer.new(klass.compile!, klass.__flexr_config, state)
  end
end
