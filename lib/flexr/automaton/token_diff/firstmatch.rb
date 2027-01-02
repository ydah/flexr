# frozen_string_literal: true

require_relative "../byte_class_set"

module Flexr
  module Automaton
    module TokenDiff
      class Firstmatch
        Program = Data.define(:instructions, :entry, :condition, :rule)
        Proposal = Data.define(:candidate, :eligible)
        Span = Data.define(:address, :state)
        # Only programs that can still select the token have a slot, in rule order.
        Slot = Data.define(:program, :active, :proposal)
        Scan = Data.define(:slots) do
          def settled? = slots.all? { |slot| slot.active.empty? }

          def candidates = slots.filter_map { |slot| slot.proposal&.candidate }

          def endpoints = candidates.map(&:end_pos)

          def with_endpoint_ranks(ranks)
            self.class.new(slots: slots.map do |slot|
              next slot unless (proposal = slot.proposal)

              candidate = proposal.candidate
              slot.with(proposal: proposal.with(candidate: candidate.with(end_pos: ranks.fetch(candidate.end_pos))))
            end)
          end
        end

        OPCODES = %i[accept byte choice loop loop_end line_end not_lf predicate context_predicate left_anchor span].freeze
        private_constant :Program, :Proposal, :Slot, :Scan, :Span, :OPCODES

        attr_reader :labels, :graphs, :byte_classes

        def initialize(rules, encoding)
          @encoding = encoding
          @programs = []
          @groups = rules.map do |rule|
            rule.patterns.each_index.map do |index|
              @programs.length.tap { @programs << program_for(rule, index) }
            end
          end
          @group_ids = @groups.each_with_index.flat_map { |indices, id| indices.map { id } }
          @labels = @programs.map(&:condition)
          @graphs = []
          spans = []
          classes = ByteClassSet.new
          @programs.each do |program|
            program.instructions.each do |kind, first, second, following|
              case kind
              when :byte then classes.add_range(first, second)
              when :predicate then @labels << first
              when :context_predicate
                @labels.concat(first.compact)
                @graphs << following if following
                @left_sensitive = true
              when :left_anchor then @left_sensitive = @track_edge = true
              when :line_end, :not_lf then @track_edge = true
              when :span then spans << first
              end
            end
          end
          spans.uniq!
          @labels.concat(spans.flat_map { |dfa| dfa.accepts.flatten })
          @graphs.concat(spans.filter_map(&:left_context))
          @left_sensitive ||= spans.any?(&:starts)
          @byte_classes = [classes.build.first, *spans.map(&:ec)]
        end

        def left_sensitive? = @left_sensitive
        def track_edge? = @track_edge

        def start(bol)
          Scan.new(slots: @programs.each_with_index.filter_map do |program, index|
            Slot.new(program: index, active: [program.entry], proposal: nil) if program.entry && (bol || !program.condition.bol_only)
          end)
        end

        # Follows every step that reads no byte. The active steps of the result are the byte and span instructions.
        def expand(scan, pos, right, graph_ids, &)
          scan.slots.map do |slot|
            slot.active.empty? ? slot : expand_slot(@programs.fetch(slot.program), slot, pos, right, graph_ids, &)
          end
        end

        def targets(slots, byte)
          slots.map do |slot|
            slot.active.filter_map do |address|
              span = address.is_a?(Span) ? address : nil
              _, first, second, following = @programs.fetch(slot.program).instructions.fetch(span ? span.address : address)
              if span
                target = byte && first.transition(span.state, byte)
                span.with(state: target) if target
              elsif byte&.between?(first, second)
                following
              end
            end.uniq
          end
        end

        def advance(slots, targets)
          following = slots.zip(targets).filter_map do |slot, active|
            slot.with(active: active) unless active.empty? && !slot.proposal
          end
          Scan.new(slots: drop_losers(following))
        end

        def winner(scan)
          each_rule(scan.slots) do |slots|
            best = best_proposal(slots)
            return best.candidate if best&.eligible
          end
          nil
        end

        private

        # A rule that has finished with a match wins over every later rule. Without a match, it can no longer win.
        def drop_losers(slots)
          return slots if slots.none? { |slot| slot.active.empty? }

          kept = []
          each_rule(slots) do |group|
            finished = group.all? { |slot| slot.active.empty? }
            eligible = finished && best_proposal(group).eligible
            kept.concat(group) if eligible || !finished
            break if eligible
          end
          kept
        end

        def each_rule(slots, &) = slots.slice_when { |left, right| @group_ids[left.program] != @group_ids[right.program] }.each(&)

        def best_proposal(slots) = slots.filter_map(&:proposal).max_by { |proposal| proposal.candidate.end_pos }

        def program_for(rule, index)
          pattern = rule.patterns.fetch(index)
          ordered = rule.contextual_patterns&.[](index)
          raise UnsupportedFirstmatch, "firstmatch pattern #{pattern.inspect} has no ordered program" if ordered.nil? || ordered.replay == :folding
          replay_encoding = ordered.regexp.encoding
          raise UnsupportedFirstmatch, "firstmatch pattern #{pattern.inspect} has #{replay_encoding} replay encoding on #{@encoding} input" unless
            [Encoding::US_ASCII, @encoding].include?(replay_encoding)

          unsupported = ordered.instructions.find { |kind, *| !OPCODES.include?(kind) }
          raise UnsupportedFirstmatch, "firstmatch pattern #{pattern.inspect} uses #{unsupported.first}" if unsupported

          Program.new(instructions: ordered.instructions, entry: ordered.entry,
                      condition: rule.pattern_conditions.fetch(index), rule: rule)
        end

        def expand_slot(program, slot, pos, right, graph_ids)
          pending = slot.active.reverse.map { |address| [address, 0] }
          seen = {}
          active = []
          proposal = slot.proposal
          until pending.empty?
            address, idle_loops = pending.pop
            while address
              key = [address, idle_loops]
              break if seen[key]

              seen[key] = true
              span = address.is_a?(Span) ? address : nil
              pc = span ? span.address : address
              kind, first, second, following = program.instructions.fetch(pc)
              case kind
              when :accept
                eligible = pos.utf8.zero? && right.accepts?(program.condition.end_anchor, pos.right)
                candidate, eligible = yield(program.rule, eligible)
                proposal = Proposal.new(candidate: candidate, eligible: eligible)
                pending.clear
                break
              when :byte
                active << pc if following
                break
              when :span
                state = span ? span.state : span_start(first, pos.left, graph_ids)
                active << Span.new(address: pc, state: state)
                break unless first.accepts.fetch(state).any? { |label| right.accepts?(label.end_anchor, pos.right) }

                address = second
              when :choice, :loop
                pending << [second, idle_loops]
                idle_loops += 1 if kind == :loop
                address = first
              when :loop_end
                address = idle_loops.zero? ? first : second
                idle_loops -= 1 unless idle_loops.zero?
              when :line_end, :not_lf, :predicate, :context_predicate, :left_anchor
                address = assertion_target(kind, first, second, following, pos, right, graph_ids)
              end
            end
          end
          Slot.new(program: slot.program, active: active, proposal: proposal)
        end

        def assertion_target(kind, first, second, following, pos, right, graph_ids)
          case kind
          when :line_end
            first if right.accepts?(true, pos.right)
          when :not_lf
            first if right.accepts?(EndContext::EOF | EndContext::OTHER, pos.right)
          when :predicate
            second if right.accepts?(first.end_anchor, pos.right)
          when :context_predicate
            context = following ? pos.left.fetch(graph_ids.fetch(following) + 1) : pos.left.first
            label = first.fetch(context)
            second if label && right.accepts?(label.end_anchor, pos.right)
          when :left_anchor
            context = pos.left.first
            second if context == LeftContext::SOURCE_START ||
                      (first == :line_start && context == LeftContext::AFTER_LF && !right.accepts?(EndContext::EOF, pos.right))
          end
        end

        def span_start(dfa, left, graph_ids)
          return dfa.start unless dfa.starts

          graph = dfa.left_context
          context = graph ? left.fetch(graph_ids.fetch(graph) + 1) : left.first
          dfa.start_for(context)
        end
      end
    end
  end
end
