# frozen_string_literal: true

require_relative "target"
require_relative "regexp_source"

module Flexr
  module Export
    # Shared rules for editor engines that tokenize one line at a time and try a state's patterns in order.
    # Patterns are written from Flexr's parsed regexp, so the ordered model proves the regexp text that is
    # exported. A rule that continues past a line feed is exported as a region, and a region commits as soon
    # as its opening literal matches, so no later rule may match where that literal starts.
    class LineTarget < Target
      private

      def dialect = raise NotImplementedError

      def emitted_states = @parsed.states.keys

      def check_regexp!(_ast, _rule) = nil

      def check_end_of_document!(_dfa, _rule) = nil

      def renderer = @renderer ||= RegexpSource.new(dialect)

      def entry(rule, ast, effect, _regexp)
        choice_entry(rule, ast, effect)
      rescue Blocked
        choices = RegexpSource.choices(ast)
        raise if choices.one?

        # An ordered engine tries the choices of a regexp in the same order as patterns.
        split_entries(rule, choices, effect) || raise
      end

      def split_entries(rule, choices, effect)
        choices.map { |choice| choice_entry(rule, choice, effect) }
      rescue Blocked
        nil
      end

      # An engine sees nothing after the line feed of a line.
      def check_ahead!(entry, lookaheads)
        dfas = lookaheads.map { |node| compile(::Regexp.new(render(node.child, entry.rule))) }
        later = entry.region || Lines.line_feed?(compile(entry.projection)) || dfas.any? { |dfa| Lines.crossing_witness(dfa) }
        return unless later || (final_line_feed? && dfas.any? { |dfa| Lines.line_feed?(dfa) })

        unsupported!("#{label} matches one line at a time, but this rule depends on the text after a line feed", entry.rule.span,
                     note: ("write $ for the end of a line, as in (?=[ ]|$) for (?=[ \\n])" unless later))
      end

      # Whether the engine adds a line feed to the last line.
      def final_line_feed? = false

      def choice_entry(rule, ast, effect)
        check_regexp!(ast, rule)
        region = Lines.regexp_region(ast)
        return region_entry(rule, effect, region) if region && Regexp::AST.absence?(ast)

        source = render(ast, rule)
        projection = ::Regexp.new(source)
        dfa = compile(projection)
        witness = Lines.crossing_witness(dfa)
        unless witness
          check_end_of_document!(dfa, rule)
          return Entry.new(rule: rule, effect: effect, projection: projection, source: renderer.render(ast))
        end
        return region_entry(rule, effect, region) if region

        run = Lines.run(ast)
        if run
          unsupported!("#{label} export cannot repeat a state operation when a character run continues on the next line", rule.span) unless
            effect.state_operations.empty?
          return Entry.new(rule: rule, effect: effect, projection: projection, source: renderer.render(ast), run: run)
        end

        region = Lines.equivalent_region(dfa) { |candidate| compile(::Regexp.new(region_projection(candidate))) }
        return region_entry(rule, effect, region) if region

        unsupported!("#{label} matches one line at a time, but this rule can match #{witness.inspect} across a line feed", rule.span,
                     note: 'write a block as \/\*(?~\*\/)\*\/ or a delimited string as \"(?:\\\\.|[^"\\\\])*\"')
      end

      # An engine cannot look past a line feed, and TextMate adds one to the last line.
      def guardable?(entry) = super && !Lines.line_feed?(compile(entry.projection))

      def extended_guard(...)
        guard = super
        guard if guard && !RegexpSource.include?(guard.ranges, Lines::LINE_FEED)
      end

      def rewritten(entry, ast) = super.with(source: renderer.render(ast))

      def source(entry) = entry.in_context(entry.guard ? guarded(entry, renderer) : entry.source, renderer)

      def render(ast, rule)
        onigmo.render(ast)
      rescue RegexpSource::Unrenderable => e
        unsupported!("#{label} export cannot represent #{e.message} in this regexp", rule.span)
      end

      def region_entry(rule, effect, region)
        unsupported!("#{label} export cannot combine a multiline rule with state operations", rule.span) unless
          effect.state_operations.empty?

        Entry.new(rule: rule, effect: effect, projection: ::Regexp.new(region_projection(region)), source: nil, region: region)
      end

      # Parts of a region in the target's regexp syntax.
      def region_parts(region, writer = renderer)
        stops = [region.close[0], region.escape].compact.map { |character| [character.ord, character.ord] }
        {
          open: writer.literal(region.open),
          close: region.escape == region.close ? "#{writer.literal(region.close)}(?!#{writer.literal(region.close)})" : region_close(region, writer),
          escape: region.escape && "#{writer.literal(region.escape)}#{writer.set(region.escaped)}",
          run: "#{writer.set(RegexpSource.complement(stops))}+",
          any: region.body ? nil : writer.set(RegexpSource::ANY)
        }
      end

      # The ordered model reads the whole input. These checks cover what changes when the engine stops at line feeds.
      def verify_lines!(entries)
        emitted_states.each do |state|
          active = entries.select { |entry| active?(entry, state) }
          active.each_with_index do |entry, index|
            verify_region_commit!(entry, active.drop(index + 1)) if entry.region && !@allow_unclosed
            verify_run_resumes!(entry, active.first(index)) if entry.run
          end
        end
      end

      # A region is entered when its opening literal matches, before later rules are tried.
      def verify_region_commit!(entry, later_entries)
        later_entries.each do |later|
          witness = Lines.shared_start(selection_dfa(later), entry.region.open)
          next unless witness

          unsupported!("#{label} enters the multiline rule at #{entry.region.open.inspect} without trying later rules, " \
                       "but this rule can also match at the start of #{witness.inspect}", later.rule.span,
                       note: "the choice differs only where the multiline rule is not closed; add --allow-unclosed to accept that")
        end
      end

      # The engine matches the part of a run on the next line from a fresh start, where earlier rules come first.
      def verify_run_resumes!(entry, earlier_entries)
        run = compile(::Regexp.new(onigmo.set(entry.run)))
        earlier_entries.each do |earlier|
          witness = Lines.start_within(selection_dfa(earlier), run)
          next unless witness

          unsupported!("#{label} resumes the run of #{entry.rule.patterns.first.inspect} at the start of the next line, " \
                       "where this earlier rule matches first for #{"\n#{witness}".inspect}", earlier.rule.span)
        end
      end

      def selection_dfa(entry)
        @selection_dfas ||= {}
        @selection_dfas[entry] ||= if entry.region
          compile(::Regexp.new(onigmo.literal(entry.region.open)))
        else
          compile(entry.projection)
        end
      end

      # The text of a lookahead can be empty, as in `(?=[ ]*$)`.
      def compile(regexp)
        Flexr.compile_pattern(regexp, options: { unicode: @options[:unicode] == true, allow_empty_match: true }, encoding: @encoding)
      end

      def scope_names
        class_names.map { |name| name.gsub(/([a-z0-9])([A-Z])/, '\1_\2').downcase }
      end
    end
  end
end
