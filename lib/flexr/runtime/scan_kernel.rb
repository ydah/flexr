# frozen_string_literal: true

module Flexr
  module Runtime
    # Ruby source for every DFA scan loop. Each scanner fills the slots of
    # scan_loop with fragments from this module. The table generator emits the
    # source into generated lexers. The runtime defines its scanner methods
    # from the same source with class_eval, and standalone lexers embed it.
    # The source contains only fixed local names, method names, and integers.
    module ScanKernel
      module_function

      # The one loop shape. Fragments run in this order for every byte.
      def scan_loop(condition:, transition:, head: [], fetch: [], after_transition: [], after_advance: [], accept: [])
        body = [*head, *fetch, *transition, *after_transition, "cursor += 1", *after_advance, *accept]
        ["while #{condition}", *body.map { |line| "  #{line}" }, "end"]
      end

      def transition(layout, lazy: nil)
        case layout
        when :direct then ["current = direct_nxt[(current * direct_classes) + ec[byte]]", "break if current < 0"]
        when :direct_value
          ["value = direct_nxt[(current * direct_classes) + ec[byte]]", "current = value >= 0 ? value : nil",
           "break unless current"]
        when :dfa then ["current = dfa.transition(current, byte)", "break unless current"]
        # The interpreter's transition method follows its backend and lets test doubles observe rows.
        when :method then ["current = transition(dfa, current, byte)", "break unless current"]
        when :rows
          return ["current = transitions[current][ec[byte]]", "break unless current"] unless lazy

          # On-demand DFAs leave unexplored cells nil until a transition builds them. False is a known dead end.
          ["target = transitions[current][ec[byte]]", "unless target", "  if target.nil?",
           "    target = dfa.transition(current, byte)", "    memo_states = #{lazy}", "  end", "  break unless target", "end",
           "current = target"]
        else raise ArgumentError, "unknown scan layout: #{layout.inspect}"
        end
      end

      def step(lexer, guarded: true) = "#{lexer}consume_step!#{' if guarded_steps' if guarded}"

      def token_limit(rule, lexer: "")
        ["if check_token_limit", "  size = cursor - token_start",
         "  #{lexer}defer_token_size_check!(size, rule: #{rule}) if size > token_limit", "end"]
      end

      # Resume from a memoized suffix when the state has no acceptance of its own.
      def backup_suffix(acceptance, lexer: "", update: false)
        lines = ["if !#{acceptance} && memo_states&.[](current)",
                 "  suffix = #{lexer}__flexr_backup_suffix(dfa, memo_states, current, cursor, position)",
                 "  break if suffix == false", "  if suffix", "    current, cursor = suffix"]
        lines << "    #{acceptance} = accepts[current].first" if update
        lines.push("  end", "end")
      end

      def acceleration(test, acceptance:, call:, consider:, region: nil, token_rule: false)
        lines = ["if #{test}"]
        lines << "  region = #{region}" if region
        lines << "  acceptance = #{acceptance}"
        lines << "  token_rule = acceptance&.rule_index" if token_rule
        lines.push("  accelerated_end = #{call}", "  if accelerated_end && accelerated_end > cursor")
        lines.push("    cursor = accelerated_end", *consider.map { |line| "    #{line}" }, "    next", "  end", "end")
      end

      # Store `rule` in the scanner's reusable Match as the selected token.
      def record(match:, start:, finish: "cursor", total: finish, assign: "||=")
        ["best #{assign} (#{match} ||= Flexr::Runtime::Match.new)", "best.rule = rule", "best.start_pos = #{start}",
         "best.end_pos = #{finish}", "best.total_end_pos = #{total}"]
      end

      # The end of `followed_by:` context after a body that ends at the cursor.
      def trailing_end
        ["trailing_size = trailing_length(rule, buffer, cursor)", "next if rule.trailing && trailing_size.nil?",
         "total_end = cursor + (trailing_size || 0)"]
      end

      # Record the first acceptance of the state as the current longest match.
      def first_acceptance(match:, captures: false)
        lines = ["rule = rules.fetch(acceptance.rule_index)", *record(match: match, start: "position")]
        lines << "best.capture = rule.capture_patterns&.[](acceptance.pattern_index)" if captures
        lines
      end

      # Longest match over a fixed byte source.
      def loop_source(layout:, backup: false, lazy: nil, winners: false, profile_loops: false,
                      captures: false, lexer: "", match: "@__flexr_generated_match", indent: "", tail: nil, accept: nil)
        after = []
        if profile_loops
          after.push("if profile_loops && (strategy = profile_loops[current])",
                     "  cursor = __flexr_generated_profile_skip(source, cursor, strategy)", "end")
        end
        after << "acceptance = #{winners ? 'winners[current]' : 'accepts[current].first'}"
        after.concat(backup_suffix("acceptance", lexer: lexer, update: true)) if backup
        # A caller that passes accept selects the token after the loop.
        unless accept
          accept = ["next unless acceptance", "winner = acceptance", "winner_end = cursor"]
          capture = ["best.capture = rule.capture_patterns&.[](winner.pattern_index)"] if captures
          tail ||= ["return unless winner", "rule = #{winners ? 'winner' : 'rules.fetch(winner.rule_index)'}",
                    *record(match: match, start: "position", finish: "winner_end", assign: "="), *capture, "return best"]
        end
        lines = scan_loop(condition: "(byte = source.getbyte(cursor))", transition: transition(layout, lazy: lazy),
                          after_advance: after, accept: accept)
        (lines + tail).map { |line| "#{indent}#{line}" }
      end

      # Track lines and columns across tokens. No newline or multibyte
      # character starts between position and plain.
      # Tokens of BINARY lexers can start inside a character of a UTF-8 String, where byteindex raises. The copy shares its bytes.
      def token_end(locate: "location_after(", binary: false)
        bytes = binary ? "(source.encoding == ::Encoding::BINARY ? source : source.b)" : "source"
        ["plain = #{bytes}.byteindex(breaks, position) || limit if ending > plain", "if ending <= plain",
         "  line_end = line", "  column_end = column + ending - position", "else",
         "  line_end, column_end = #{locate}position, ending, line: line, column: column)", "end"]
      end

      def struct_token(type, value)
        ["result << Flexr::Runtime::Token.__flexr_build(", "  type: #{type}, value: #{value},",
         "  location: Flexr::Runtime::Location.__flexr_build(",
         "    filename: filename, byte_begin: position, byte_end: ending,",
         "    line_begin: line, column_begin: column, line_end: line_end, column_end: column_end", "  )", ")"]
      end

      # A token of the default channel takes the trivia before it. The tokens of other channels are that trivia.
      def channel_token(type, value, channel)
        token = struct_token(type, value)
        build = lambda do |target, name, trivia|
          ["#{target} << Flexr::Runtime::ChannelToken.__flexr_build(", "  channel: #{name}, leading_trivia: #{trivia},", *token.drop(1)]
        end
        return build.call("(trivia ||= [])", channel, "Flexr::Runtime::EMPTY_TRIVIA") if channel

        ["if trivia", *indent(build.call("result", ":default", "trivia")), "  trivia = nil", "else", *indent(token), "end"]
      end

      # Collect tokens of rules that only emit or skip, for at most 256 bytes a
      # call so the JIT compiles the loop during a large input. Returns false at
      # the first match of another rule, without a match, and at the end.
      # `find` sets rule_index and ending for a position, or breaks.
      def collection_source(name:, struct:, find:, head: [], follow: [], save: [], binary: false, keywords: false, channels: false)
        head += ["keywords = keyword_tables"] if keywords
        head += ["channels = token_channels"] if channels
        lines = ["def #{name}(machine, source, types, result, progress)", *indent(head),
                 "  limit = source.bytesize", "  position, last_start, text#{', line, column, plain, filename, breaks' if struct}#{', trivia' if channels} = progress",
                 "  stop = position + 256", "  stop = limit if stop > limit", "  while position < stop"]
        emission = if channels
          channel_token("type", "text", nil)
        else
          struct ? struct_token("type", "text") : ["result << [type, text]"]
        end
        body = [*find, "type = types[rule_index]", "break if type == false"]
        body.concat(token_end(locate: "@lexer.__send__(:location_after, ", binary: binary)) if struct
        emission = ["entry = keywords[rule_index]&.[](Flexr::Keywords.spelling(text))", "type = entry.first if entry", *emission] if keywords
        emission = ["if (channel = channels[rule_index])", *indent(channel_token("type", "text", "channel")), "  type = nil", "else", *indent(emission), "end"] if channels
        body.push("if type", "  text = source.byteslice(position, ending - position)", *indent(emission), "else", "  text = nil", "end",
                  "last_start = position", "position = ending", *follow)
        body.push("line = line_end", "column = column_end") if struct
        lines.concat(indent(indent(body)))
        lines.push("  end", "  progress[0] = position", "  progress[1] = last_start", "  progress[2] = text")
        lines.push("  progress[3] = line", "  progress[4] = column", "  progress[5] = plain") if struct
        lines.push("  progress[8] = trivia") if channels
        lines.push(*indent(save), "  position >= stop && position < limit", "end").join("\n")
      end

      # The parts of a collection that walks the tables of a machine.
      def table_collection(layout, conditions:, filters:, keywords: false, shortest: false)
        lazy = layout == :lazy
        head = ["dfa = machine.dfa", "accepts = dfa.accepts", "start = dfa.start", *INTERPRETER_LAYOUTS.fetch(layout).last,
                "memo_states = backup_memo_states_for(machine, #{lazy})"]
        current = "start"
        accept = ["next unless acceptance", "winner = acceptance", "winner_end = cursor", "break"] if shortest
        if conditions
          head.push("starts = starts_after(machine)", "buffer = @lexer.buffer")
          current = "(position.positive? && starts[source.getbyte(position - 1)]) || @lexer.__flexr_dfa_start(dfa, position)"
          accept = ["next unless acceptance", "winner = acceptance", "winner_state = current", "winner_end = cursor"]
          resolve = ["if winner.bol_only || winner.end_anchor", "  bol = position.zero? || source.getbyte(position - 1) == 0x0a",
                     "  winner = accepts[winner_state].find do |entry|",
                     "    (!entry.bol_only || bol) && entry.valid_end_at?(buffer, winner_end, @lexer, @rules[entry.rule_index], position)",
                     "  end", "  break unless winner", "end"]
        end
        if filters
          # Rules of other contexts only leave the acceptances of the DFA.
          head.push("contexts = token_contexts", "dfas = filtered_dfas(machine)", "context = @lexer.__flexr_token_context",
                    "dfa = dfas[context]", "accepts = dfa.accepts")
          head.push("filters = @lexer.class.__flexr_token_filters") if keywords
          following = keywords ? "(filters.context(type) if type)" : "contexts[rule_index]"
          follow = ["if (following = #{following}) && following != context", "  context = following",
                    "  dfa = dfas[context]", "  accepts = dfa.accepts", "end"]
          save = ["@lexer.instance_variable_set(:@__flexr_token_context, context)"]
        end
        find = ["current = #{current}", "cursor = position", "winner = nil",
                *loop_source(layout: lazy ? :rows : layout, backup: true, lexer: "@lexer.", accept: accept, tail: [],
                             lazy: ("backup_memo_states_for(machine, true)" if lazy)),
                "break unless winner", *resolve, "rule_index = winner.rule_index", "ending = winner_end"]
        { head: head, find: find, follow: follow || [], save: save || [] }
      end

      # The parts of a collection that calls batch_match, which leaves empty matches to next_token.
      def match_collection
        { find: ["match = batch_match(machine, position)", "break unless match && match.end_pos > position",
                 "rule_index = match.rule.index", "ending = match.end_pos"] }
      end

      BUFFER_CONDITION = "cursor < (source ? source.bytesize : buffer.bytesize) || buffer.ensure_available?(cursor + 1)"
      BUFFER_FETCH = "byte = source ? source.getbyte(cursor) : buffer.getbyte(cursor)"

      # Longest match over a buffer that may still be loading: guarded,
      # limited, mutable, streaming, push, and relex input. Each accepting
      # state either goes through a selection method (`consider`) or records
      # its first acceptance (`first`).
      def buffer_loop(layout:, accelerate:, select:, lexer: "", backup: false, lazy: nil,
                      acceptance: "resource_acceptance", accepts: "dfa.accepts", captures: false,
                      match: "@__flexr_generated_match", after: [])
        after_advance = ["#{acceptance} = #{accepts}[current].first"]
        rule = if select == :first
          "#{acceptance}&.rule_index"
        else
          after_advance << "resource_rule = #{acceptance}&.rule_index"
          "resource_rule"
        end
        after_advance.concat(token_limit(rule, lexer: lexer))
        after_advance.concat(backup_suffix(acceptance, lexer: lexer, update: select == :first)) if backup
        accept = if select == :first
          ["next unless acceptance", *first_acceptance(match: match, captures: captures)]
        else
          ["best = #{select}"]
        end
        after_transition = []
        after_transition << "memo_states = #{lazy}" if lazy
        scan_loop(condition: BUFFER_CONDITION, head: accelerate, fetch: [BUFFER_FETCH, step(lexer)],
                  transition: transition(layout), after_transition: after_transition, after_advance: after_advance,
                  accept: accept + after)
      end

      # Selection among the acceptances of one state: anchors, end context,
      # parser expectations, trailing context, then length, priority, and
      # definition order.
      def selection(accepts:, rules:, match:, lexer: "", start: "position", conditions: [], trailing: false,
                    tie: "rule.loses_priority_tie?(best.rule)", captures: false, token_limit: nil)
        lines = ["#{accepts}.each do |acceptance|"]
        body = []
        body << "rule = #{rules}.fetch(acceptance.rule_index)" if trailing
        body << "next if acceptance.bol_only && !#{lexer}beginning_of_line?"
        body.concat(conditions.map { |condition| "next #{condition}" })
        body << "rule = #{rules}.fetch(acceptance.rule_index)" unless trailing
        total = "cursor"
        if trailing
          body.concat(trailing_end)
          total = "total_end"
        end
        body.push("next if best && #{total} < best.total_end_pos", "next if best && #{total} == best.total_end_pos &&",
                  "  #{tie}")
        body << "next if best && cursor == best.end_pos && rule.equal?(best.rule) && rule.capture_patterns" if captures
        body << "#{token_limit}(cursor, #{start}, rule: rule)" if token_limit
        body.concat(record(match: match, start: start, total: total))
        body << "best.capture = rule.capture_patterns&.[](acceptance.pattern_index)" if captures
        lines.concat(body.map { |line| "  #{line}" })
        lines.push("end", "best")
      end

      # Longest trailing context after a body. Shortest-match states stop at
      # scalar boundaries.
      def trailer_source(name, scalar: false)
        lines = ["def #{name}(rule, buffer, start)", "  return 0 unless rule.trailing"]
        lines << "  return trailing_length(rule, buffer, start) if @config.encoding == Encoding::BINARY" if scalar
        lines.push("  dfa = rule.trailing_dfa || trailing_dfa(rule.trailing)", "  current = @lexer.__flexr_dfa_start(dfa, start)",
                   "  cursor = start")
        lines << "  scalar = 0" if scalar
        lines << "  longest = 0 if trailing_accept?(dfa, current, buffer, cursor, start, rule)"
        accept = "longest = size if #{'scalar.zero? && ' if scalar}trailing_accept?(dfa, current, buffer, cursor, start, rule)"
        # A push source cannot extend a dead state, so stop before asking it for more input.
        tail = scalar ? [] : ["break if buffer.push_source && cursor == buffer.bytesize && dfa.transitions.fetch(current).none?"]
        lines.concat(indent(scan_loop(
          condition: "buffer.ensure_available?(cursor + 1)", fetch: ["byte = buffer.getbyte(cursor)"],
          transition: transition(:dfa), after_transition: scalar ? ["scalar = UTF8_ROWS[scalar][byte]", "break unless scalar"] : [],
          after_advance: [step("@lexer.", guarded: false), "size = cursor - start", "@lexer.ensure_lookahead_size!(size, rule: rule)"],
          accept: [accept, *tail]
        )))
        lines.push("  longest", "end", "private :#{name}")
      end

      # Layout => [selection test, table locals]. The last selected layout needs no test.
      INTERPRETER_LAYOUTS = {
        direct: ["dfa.direct", ["direct = dfa.direct", "direct_nxt = direct.fetch(:nxt)",
                                "direct_classes = direct.fetch(:classes)", "ec = dfa.ec"]],
        lazy: ["dfa.respond_to?(:backup_memo_states)", ["transitions = dfa.transitions", "ec = dfa.ec"]],
        rows: [nil, ["transitions = dfa.transitions", "ec = dfa.ec"]]
      }.freeze

      def fixed_source(layouts)
        fixed_scanner(layouts, ["def scan_fixed_source(machine, position, source)", "  dfa = machine.dfa", "  accepts = dfa.accepts",
                                "  rules = @rules", "  current = dfa.start"], match: "@fast_match", captures: true)
          .push("private :scan_fixed_source")
      end

      # Bytes of trailing context that a token can read before the linear scan takes over.
      TRAILING_STEPS = 256

      # Longest match over a fixed source whose last accepting state has end conditions. Returns false if no rule matches,
      # and nil if the full scan has to decide.
      def last_acceptance_source(layouts)
        accept = ["next unless acceptance", "outcome = outcomes[current]", "if outcome.trailers",
                  "  if trailer_starts?(outcome.trailers, source, cursor, position)", "    return unless outcome.trailing",
                  "    outcome.trailing.each do |rule, trailer, capture|", "      state = trailer.start", "      ending = cursor",
                  "      total = nil",
                  "      while (byte = source.getbyte(ending)) && (state = trailer.transition(state, byte))",
                  "        return if (trailing_steps -= 1).zero?",
                  "        ending += 1", "        total = ending unless trailer.accepts[state].empty?", "      end",
                  "      next if !total || total < trailed_total || (total == trailed_total && rule.loses_priority_tie?(trailed))",
                  "      trailed = rule", "      trailed_end = cursor", "      trailed_total = total", "      trailed_capture = capture", "    end", "  end",
                  "  next unless outcome.rule", "end",
                  "winner = outcome", "winner_state = current", "winner_end = cursor"]
        tail = ["if trailed && (!winner || trailed_total >= winner_end)",
                "  if !winner || trailed_total > winner_end || (!winner.conditional && winner.rule.loses_priority_tie?(trailed))",
                "    match = reusable_match(trailed, position, trailed_end, trailed_total)", "    match.capture = trailed_capture",
                "    return match", "  end",
                "  return if winner.conditional", "end", "return false unless winner",
                "return consider_acceptances(machine, winner_state, winner_end, position, @lexer.buffer, nil) if winner.conditional",
                "match = reusable_match(winner.rule, position, winner_end, winner_end)", "match.capture = winner.capture", "match"]
        head = ["def scan_last_acceptance(machine, position, source, outcomes)", "  dfa = machine.dfa", "  accepts = dfa.accepts",
                "  current = @lexer.__flexr_dfa_start(dfa, position)", "  winner = nil", "  trailed = trailed_end = trailed_capture = nil",
                "  trailed_total = position", "  trailing_steps = #{TRAILING_STEPS}"]
        [*fixed_scanner(layouts, head, accept: accept, tail: tail), ""].join("\n")
      end

      def fixed_scanner(layouts, head, **loop)
        lines = [*head, "  cursor = position"]
        indent = layouts.one? ? "  " : "    "
        layouts.each_with_index do |name, index|
          test, tables = INTERPRETER_LAYOUTS.fetch(name)
          unless layouts.one?
            lines << if index.zero? then "  if #{test}"
                     elsif index == layouts.length - 1 then "  else"
                     else "  elsif #{test}"
                     end
          end
          lazy = name == :lazy
          lines.concat(tables.map { |table| "#{indent}#{table}" })
          lines << "#{indent}memo_states = backup_memo_states_for(machine, #{lazy})"
          lines.concat(loop_source(layout: lazy ? :rows : name, backup: true, lazy: ("backup_memo_states_for(machine, true)" if lazy),
                                   lexer: "@lexer.", indent: indent, **loop))
        end
        lines << "  end" unless layouts.one?
        lines << "end"
      end

      # The interpreter's conditioned scan: the generated conditions loop with
      # parser expectations, trailing context, and push refills. Only runtime
      # lexers build tables on demand; loaded artifacts are eager.
      def conditions_source(lazy: true)
        lines = [
          "def scan_with_conditions(machine, position, expected, simple: false)", "  buffer = @lexer.buffer",
          "  source = @scan_source", "  dfa = machine.dfa"
        ]
        lines << "  lazy = dfa.respond_to?(:backup_memo_states)" if lazy
        lines.push(
          "  push = buffer.push_source", "  current = @lexer.__flexr_dfa_start(dfa, position)",
          "  memo_states = backup_memo_states_for(machine, #{lazy ? 'lazy' : 'false'})", "  best = nil", "  cursor = position",
          "  best = consider_acceptances(machine, current, cursor, position, buffer, best, expected) if " \
          "@config.options[:allow_empty_match]",
          "  acceleration_regions = acceleration_regions_for(machine) if !simple && !expected && #{'!lazy && ' if lazy}" \
          "acceleration_enabled?",
          "  guarded_steps = @lexer.scan_steps_guarded?", "  check_token_limit = @lexer.token_limit_required?",
          "  token_start = @lexer.more_text_start || position", "  token_limit = @lexer.max_token_size"
        )
        accelerate = acceleration(
          "acceleration_regions && !memo_states&.[](current) && (region = acceleration_regions[current]) && " \
          "!@disabled_auto_acceleration&.key?(region)",
          acceptance: "dfa.accepts[current].first", token_rule: true,
          call: "accelerate(region, buffer, cursor, token_rule: token_rule, token_start: position)",
          consider: ["best = consider_acceptances(machine, current, cursor, position, buffer, best)"]
        )
        push = ["next unless push && cursor == buffer.bytesize", "break if dfa.transitions.fetch(current).none?",
                "limit_push_refill(push, machine, cursor, best.end_pos) if simple && best"]
        lines.concat(indent(buffer_loop(
          layout: :method, accelerate: accelerate, lexer: "@lexer.", backup: true,
          lazy: ("backup_memo_states_for(machine, lazy) if lazy" if lazy), after: push,
          select: "consider_acceptances(machine, current, cursor, position, buffer, best, expected, check_boundary: !simple)"
        )))
        lines.push("  best", "end", "private :scan_with_conditions")
      end

      def consider_source
        lines = ["def consider_acceptances(machine, state, cursor, position, buffer, best, expected = nil, check_boundary: true)"]
        lines.concat(indent(selection(
          accepts: "machine.dfa.accepts[state]", rules: "@rules", lexer: "@lexer.", match: "@match", trailing: true,
          conditions: ["if check_boundary && !@lexer.utf8_boundary?(cursor)",
                       "if expected && !expected_rule?(rule, expected, buffer, position, cursor)",
                       "unless acceptance.valid_end_at?(buffer, cursor, @lexer, rule)"],
          captures: true, token_limit: "ensure_token_size!"
        )))
        lines.push("end", "private :consider_acceptances")
      end

      def interpreter_source(layouts = INTERPRETER_LAYOUTS.keys)
        [*fixed_source(layouts), *conditions_source(lazy: layouts.include?(:lazy)), *consider_source,
         *trailer_source(:trailing_length), ""].join("\n")
      end

      def shortest_source
        lines = [
          "def scan_shortest(dfa, start, expected)", "  buffer = @lexer.buffer", "  source = nil", "  cursor = start",
          "  current = @lexer.__flexr_dfa_start(dfa, start)", "  utf8 = @config.encoding == Encoding::UTF_8", "  scalar = 0",
          "  guarded_steps = @lexer.scan_steps_guarded?",
          "  check_token_limit = @lexer.token_limit_required?", "  token_start = @lexer.more_text_start || start",
          "  token_limit = @lexer.max_token_size", "  if @config.options[:allow_empty_match]",
          "    match = shortest_acceptance(dfa.accepts[current], cursor, start, buffer, expected)",
          "    return match if match", "  end"
        ]
        lines.concat(indent(scan_loop(
          condition: BUFFER_CONDITION, fetch: [BUFFER_FETCH, step("@lexer.")], transition: transition(:method),
          after_transition: ["scalar = UTF8_ROWS[scalar][byte] if utf8", "break unless scalar"],
          after_advance: token_limit("dfa.accepts[current].first&.rule_index", lexer: "@lexer."),
          accept: ["next unless scalar.zero?",
                   "match = shortest_acceptance(dfa.accepts[current], cursor, start, buffer, expected)",
                   "return match if match"]
        )))
        lines.push("  nil", "end", "private :scan_shortest", *trailer_source(:shortest_trailing_length, scalar: true), "")
        lines.join("\n")
      end

      # Bodies with trailing context over a fully loaded String. Each pending
      # trailer runs beside the body DFA, so the scan reads every byte once.
      def tagged_trailing_source
        accept = [
          "if current && (cursor != position || @config.options[:allow_empty_match])",
          "  each_body_acceptance(dfa.accepts[current], cursor, position, buffer, expected) do |acceptance, rule|",
          "    if rule.trailing", "      start_tagged_trailer(frontier, acceptance, rule, cursor, position)",
          "    elsif preferred_tagged_match?(best, rule, cursor, cursor)", "      best = reusable_match(rule, position, cursor, cursor)",
          "      best.capture = rule.capture_patterns&.[](acceptance.pattern_index)",
          "    end", "  end", "end",
          "frontier.each do |(_, trailer_state, _), boundary|",
          "  next unless preferred_tagged_match?(best, boundary.rule, boundary.body_end, cursor)",
          "  next unless trailing_accept?(boundary.dfa, trailer_state, buffer, cursor, boundary.body_end, boundary.rule)",
          "  best = reusable_match(boundary.rule, position, boundary.body_end, cursor)", "  best.capture = boundary.capture", "end"
        ]
        lines = [
          "def scan_tagged_trailing(machine, position, expected)", "  dfa = machine.dfa", "  buffer = @lexer.buffer",
          "  current = @lexer.__flexr_dfa_start(dfa, position)",
          "  regions = acceleration_regions_for(machine) if !expected && acceleration_enabled?",
          "  frontier = {}", "  next_frontier = {}", "  cursor = position", "  best = nil",
          *indent(accept)
        ]
        accelerate = acceleration(
          "current && frontier.empty? && (region = regions&.[](current)) && !@disabled_auto_acceleration&.key?(region)",
          acceptance: "dfa.accepts[current].first", token_rule: true, consider: accept,
          call: "accelerate(region, buffer, cursor, token_rule: token_rule, token_start: position)"
        )
        lines.concat(indent(scan_loop(
          condition: "cursor < buffer.bytesize", head: accelerate, fetch: ["byte = buffer.getbyte(cursor)"],
          # The body may die while a trailer is still running.
          transition: ["current = transition(dfa, current, byte) if current"],
          after_transition: ["advance_tagged_trailers(frontier, next_frontier, byte)",
                             "frontier, next_frontier = next_frontier, frontier", "break unless current || !frontier.empty?"],
          accept: accept
        )))
        lines.push("  best", "end", "private :scan_tagged_trailing", "")
        lines.join("\n")
      end

      # Rule order instead of a DFA walk: the first active rule whose longest
      # regexp match passes the end checks of DFA selection. Matching and
      # streamed input stay in Runtime::Firstmatch.
      def firstmatch_source
        candidate = [
          "next if condition.bol_only && !@lexer.beginning_of_line?",
          "match = if context && loaded_trailing?(rule, context, buffer, position)",
          "  scan_loaded_source(source_scanner(buffer), context.regexp, position)", "elsif literal",
          "  match_literal(regexp, literal, buffer, position)",
          "elsif context && (!context.replay || !buffer.eof_loaded?) && (found = context.match(@lexer, rule, position)) != :folded",
          "  found", "else",
          "  streamed_match(regexp, buffer, position, reference: reference, limit: :token, rule: rule)", "end",
          "next unless match && ((context && !context.replay) || match.begin(0).zero?)",
          "next if expected && !expected_rule?(rule, expected, buffer, position, position + match[0].bytesize)",
          "[match, condition, literal]"
        ]
        body = [
          "next unless rule_active?(rule)", "next if expected && !expected_rule?(rule, expected, buffer, position)",
          "matches = patterns.filter_map do |regexp, literal, condition, context, reference|", *indent(candidate), "end",
          "match, condition, literal = matches.max_by { |candidate| candidate[0][0].bytesize }", "next unless match",
          "cursor = position + match[0].bytesize", "next unless literal || @lexer.utf8_boundary?(cursor)",
          "next if condition.end_anchor && !condition.valid_end?(buffer.getbyte(cursor))", *trailing_end,
          "ensure_token_size!(cursor, position, rule: rule)",
          *record(match: "@match", start: "position", total: "total_end", assign: "="),
          "best.capture = rule.capture_patterns&.[](condition.pattern_index) && match", "return best"
        ]
        lines = ["def scan_firstmatch(machine, position, expected)", "  buffer = @lexer.buffer",
                 "  plain = expected ? false : scan_plain_rules(machine, buffer, position)", "  return plain unless false.equal?(plain)",
                 "  firstmatch_rules(machine, buffer, position).each do |rule, patterns|",
                 *indent(indent(body)), "  end", "  nil", "end", "private :scan_firstmatch", ""]
        lines.join("\n")
      end

      # Every acceptance at a scalar boundary, for the action-free recognizer.
      def recognizer_source
        accept = [
          "row = accepts.fetch(current)", "if defer_acceptance",
          "  unless row.empty?", "    latest_acceptances = row", "    latest_finish = cursor", "  end", "else",
          "  row.each do |acceptance|", "    next if acceptance.bol_only && !bol",
          "    next if acceptance.end_anchor && !acceptance.valid_end_at?(input, cursor)",
          "    yield acceptance.rule_index, cursor", "  end", "end"
        ]
        lines = [
          "def walk(dfa, input, start, defer_acceptance: false)", "  cursor = start",
          "  bol = start.zero? || input.getbyte(start - 1) == 0x0a", "  current = dfa.start_at(input, start, bol)",
          "  return unless current", "  accepts = dfa.accepts", "  byte = input.getbyte(cursor)", "  boundary = byte && scalar_end(input, cursor, byte)",
          "  return if byte && !boundary", *indent(accept)
        ]
        lines.concat(indent(scan_loop(
          condition: "boundary", fetch: ["byte = input.getbyte(cursor)"], transition: transition(:dfa),
          after_advance: ["next unless cursor == boundary", "byte = input.getbyte(cursor)",
                          "boundary = byte && scalar_end(input, cursor, byte)"],
          accept: accept
        )))
        lines.push("  latest_acceptances&.each { |acceptance| yield acceptance.rule_index, latest_finish }", "end",
                   "private :walk", "")
        lines.join("\n")
      end

      # Continue past a state without acceptances to the next accepting
      # state, or record where the attempt failed.
      def backup_source
        lines = [
          "def __flexr_backup_suffix(dfa, memo_states, current, cursor, start)",
          "  return if scan_steps_guarded?", "  memo = @buffer.backup_memo(dfa)", "  return unless memo",
          "  text_start = @more_start || start", "  limit = text_start + @max_token_size if @token_limit_required",
          "  memo.discard_before(start)", "  ending = memo.failed_end(current, cursor)",
          "  return false if ending && (!limit || ending <= limit)", "  source = @buffer.scan_source",
          "  accepts = dfa.accepts", "  memo.clear_attempt"
        ]
        lines.concat(indent(scan_loop(
          condition: "true", head: ["memo.visit(current, cursor) if memo_states[current]"],
          fetch: ["byte = source ? source.getbyte(cursor) : @buffer.getbyte(cursor)", "break unless byte"],
          transition: transition(:dfa),
          after_advance: ["acceptance = accepts[current].first",
                          "defer_token_size_check!(cursor - text_start, rule: acceptance&.rule_index) if limit && cursor > limit"],
          accept: ["if acceptance", "  memo.clear_attempt", "  return [current, cursor]", "end",
                   "next unless memo_states[current]", "ending = memo.failed_end(current, cursor)",
                   "if ending && (!limit || ending <= limit)", "  cursor = ending", "  break", "end"]
        )))
        lines.push("  memo.finish(cursor)", "  false", "end", "")
        lines.join("\n")
      end

      def conditional_ends?(dfa)
        dfa.accepts.any? { |acceptances| acceptances.any? { |acceptance| acceptance.bol_only || acceptance.end_anchor } }
      end

      def indent(lines) = lines.map { |line| "  #{line}" }

      TARGETS = {
        interpreter: ["Flexr::Runtime::Interpreter", :class],
        recognizer: ["Flexr::Recognizer", :class],
        shortest: ["Flexr::Runtime::ShortestMatch", :module],
        tagged_trailing: ["Flexr::Runtime::TaggedTrailing", :module],
        last_acceptance: ["Flexr::Runtime::LastAcceptance", :module],
        backup: ["Flexr::Runtime::BackupScanning", :module],
        firstmatch: ["Flexr::Runtime::Firstmatch", :module]
      }.freeze

      def source_for(target, layouts: INTERPRETER_LAYOUTS.keys)
        case target
        when :interpreter then interpreter_source(layouts)
        when :recognizer then recognizer_source
        when :shortest then shortest_source
        when :tagged_trailing then tagged_trailing_source
        when :last_acceptance then last_acceptance_source(layouts)
        when :backup then backup_source
        when :firstmatch then firstmatch_source
        else raise ArgumentError, "unknown scan target: #{target.inspect}"
        end
      end

      def define(owner, target, layouts: INTERPRETER_LAYOUTS.keys)
        owner.class_eval(source_for(target, layouts: layouts), __FILE__, __LINE__)
      end

      # Scanner source for a standalone lexer. Each embedded owner is reopened
      # by its full name, so constants resolve as they do under class_eval.
      def standalone_source(targets, layouts:)
        targets.map do |target|
          path, kind = TARGETS.fetch(target)
          "#{kind} #{path}\n#{source_for(target, layouts: layouts)}end\n"
        end.join
      end
    end
  end
end
