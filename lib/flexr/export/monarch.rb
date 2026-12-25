# frozen_string_literal: true

require "json"
require_relative "line_target"
require_relative "ecmascript_check"

module Flexr
  module Export
    class Monarch < LineTarget
      TOKEN_NAME = /\A(?:[A-Za-z_][A-Za-z0-9_-]*(?:\.[A-Za-z0-9_-]+)*)?\z/
      DEFAULT_TOKENS = {
        "IDENT" => "identifier", "IDENTIFIER" => "identifier", "NAME" => "identifier", "KEYWORD" => "keyword",
        "STRING" => "string", "NUMBER" => "number", "INTEGER" => "number", "FLOAT" => "number.float",
        "COMMENT" => "comment", "OPERATOR" => "operator", "PUNCTUATION" => "delimiter", "DELIMITER" => "delimiter",
        "WHITESPACE" => "white"
      }.freeze
      SEMANTICS = Semantics.new(
        description: "a Monarch tokenizer matches one line and its line feed at a time; at the current position the first " \
                     "rule in order whose ECMAScript regexp matches wins, and next, switchTo, and @pop change the state stack",
        checks: %i[order lines ecmascript]
      )
      # Code points where Onigmo and ECMAScript shorthand classes, `.`, and case folding are known to disagree.
      PROBES = [0x0a, 0x0b, 0x0d, 0x20, 0x41, 0x61, 0x85, 0xa0, 0xdf, 0x130, 0x131, 0x17f, 0x1680, 0x2028, 0x2029,
                0x212a, 0x3000, 0xfeff, 0xffff, 0x1f642, 0x10ffff].freeze
      MAX_INPUTS = 400
      MAX_LENGTH = 48
      private_constant :TOKEN_NAME, :DEFAULT_TOKENS, :SEMANTICS, :PROBES, :MAX_INPUTS, :MAX_LENGTH

      def name = "monarch"

      def semantics = SEMANTICS

      private

      def label = "Monarch"

      def token_names = "token names"

      def dialect = :ecmascript

      def valid_token_name?(token) = TOKEN_NAME.match?(token)

      # ECMAScript fails a loop iteration that matches the empty string and backtracks into another choice, while
      # Onigmo accepts it and leaves the loop, so the two engines can match different lengths.
      def check_regexp!(ast, rule)
        return unless nullable_repetition?(ast)

        unsupported!("Monarch export cannot represent a repetition whose body can match the empty string", rule.span,
                     note: "ECMAScript and Onigmo end such loops differently; make each repeated alternative consume input")
      end

      def nullable_repetition?(node)
        case node
        when Regexp::AST::Repeat then Regexp::AST.nullable?(node.child) || nullable_repetition?(node.child)
        when Regexp::AST::Seq, Regexp::AST::Alt then node.children.any? { |child| nullable_repetition?(child) }
        when Regexp::AST::NamedCapture, Regexp::AST::Absence then nullable_repetition?(node.child)
        else false
        end
      end

      def check_effect!(rule, effect)
        return if effect.state_operations.length <= 1

        unsupported!("Monarch actions can perform only one state operation", rule.span)
      end

      # Monarch resolves a missing dotted state through its parent, and throws when @pop would empty the stack,
      # while Flexr returns to the initial state.
      def check_entries!(entries)
        @parsed.states.each do |state, config|
          next if /\A[A-Za-z0-9_]+\z/.match?(state.to_s)

          unsupported!("Monarch export requires state names of ASCII letters, digits, and underscores, not #{state.inspect}",
                       config.fetch(:location))
        end
        bottom = [:initial]
        bottom.each do |state|
          entries.each do |entry|
            next unless active?(entry, state)

            operation, target = entry.effect.state_operations.first
            bottom << target if operation == :begin_state && !bottom.include?(target)
            next unless operation == :pop

            unsupported!("Monarch cannot pop the root state, but this rule can pop in state #{state.inspect} " \
                         "when Flexr's state stack is empty", entry.rule.span)
          end
        end
      end

      def verify_ecmascript!(entries)
        pairs = []
        owners = []
        entries.each do |entry|
          sources(entry).each do |onigmo_source, ecmascript_source|
            pairs << EcmascriptCheck::Pair.new(onigmo: onigmo_source, ecmascript: ecmascript_source)
            owners << entry
          end
        end
        difference = EcmascriptCheck.new.first_difference(pairs, samples(entries))
        return unless difference

        owner = owners.fetch(difference.pair_index)
        unsupported!("Monarch regexp #{pairs.fetch(difference.pair_index).ecmascript.inspect} matches " \
                     "#{difference.ecmascript.inspect} characters in ECMAScript but #{difference.onigmo.inspect} in Onigmo " \
                     "at character #{difference.offset} of #{difference.input.inspect}", owner.rule.span)
      rescue EcmascriptCheck::Rejected => e
        unsupported!("ECMAScript rejects Monarch regexp #{pairs.fetch(e.pair_index).ecmascript.inspect}: #{e.message}",
                     owners.fetch(e.pair_index).rule.span)
      rescue EcmascriptCheck::Unavailable => e
        unsupported!("Monarch export checks ECMAScript regexps with Node.js, which could not run", nil,
                     note: "#{e.message}; install Node.js or set FLEXR_NODE to its path")
      end

      # Each regexp the tokenizer runs, as an Onigmo and ECMAScript pair.
      def sources(entry)
        return [[ordered_projection(entry).source, source(entry)]] unless entry.region

        region = entry.region
        stops = [region.close[0], region.escape].compact.map { |character| [character.ord, character.ord] }
        pieces = [[:literal, region.open], [:literal, region.close], [:run, RegexpSource.complement(stops)]]
        pieces << [:escape, region] if region.escape
        pieces.map do |kind, value|
          [onigmo, renderer].map do |writer|
            case kind
            when :literal then writer.literal(value)
            when :run then "#{writer.set(value)}+"
            when :escape then "#{writer.literal(value.escape)}#{writer.set(value.escaped)}"
            end
          end
        end
      end

      def samples(entries)
        random = Random.new(0)
        base = entries.flat_map do |entry|
          if entry.region
            region = entry.region
            body = region.body ? representatives(region.body) : PROBES
            [region.open + region.close, region.open + body.first(4).map { |codepoint| codepoint.chr(Encoding::UTF_8) }.join + region.close]
          else
            ast = Regexp::Parser.new(entry.projection.source, encoding: @encoding).parse
            Array.new(8) { |index| sample(ast, random, index) }
          end
        end
        probes = PROBES.map { |codepoint| codepoint.chr(Encoding::UTF_8) }
        inputs = base + base.flat_map { |text| probes.map { |probe| text + probe } } + base.each_cons(2).map(&:join)
        inputs.map { |text| text[0, MAX_LENGTH] }.uniq.first(MAX_INPUTS)
      end

      # A string from the regexp's language. Mode 0 takes the minimum repetition and the first choice.
      def sample(node, random, mode)
        case node
        when Regexp::AST::CodepointRange, Regexp::AST::CharClass
          choices = representatives(RegexpSource.ranges(node))
          (mode.zero? ? choices.first : choices.sample(random: random)).chr(Encoding::UTF_8)
        when Regexp::AST::Seq then node.children.map { |child| sample(child, random, mode) }.join
        when Regexp::AST::Alt then sample(mode.zero? ? node.children.first : node.children.sample(random: random), random, mode)
        when Regexp::AST::Repeat
          count = mode.zero? ? node.minimum : node.minimum + random.rand(4)
          count = [count, node.maximum].min if node.maximum
          Array.new(count) { sample(node.child, random, mode) }.join
        when Regexp::AST::NamedCapture then sample(node.child, random, mode)
        else ""
        end
      end

      def representatives(ranges)
        (ranges.flat_map { |lo, hi| [lo, hi, (lo + hi) / 2] } + PROBES.select { |codepoint| RegexpSource.include?(ranges, codepoint) }).uniq
      end

      def emit(entries)
        tokenizer = {}
        regions = {}
        taken = @parsed.states.keys.map { |state| state_name(state) }
        @parsed.states.each_key do |state|
          tokenizer[state_name(state)] = entries.select { |entry| active?(entry, state) }.map do |entry|
            next plain_rule(entry) unless entry.region

            region_state = regions[entry] ||= unique_name(taken, regions.length)
            [region_parts(entry.region).fetch(:open), { "token" => token(entry), "next" => "@#{region_state}" }]
          end
        end
        regions.each { |entry, state| tokenizer[state] = region_rules(entry) }
        language = { "defaultToken" => "invalid", "includeLF" => true, "unicode" => true, "start" => "root", "tokenizer" => tokenizer }
        JSON.pretty_generate(language) << "\n"
      end

      def plain_rule(entry)
        operation, target = entry.effect.state_operations.first
        action = case operation
        when :push then { "token" => token(entry), "next" => "@#{state_name(target)}" }
        when :pop then { "token" => token(entry), "next" => "@pop" }
        when :begin_state then { "token" => token(entry), "switchTo" => "@#{state_name(target)}" }
        else token(entry)
        end
        [source(entry), action]
      end

      def region_rules(entry)
        parts = region_parts(entry.region)
        rules = [[parts.fetch(:close), { "token" => token(entry), "next" => "@pop" }]]
        rules << [parts.fetch(:escape), token(entry)] if parts.fetch(:escape)
        rules << [parts.fetch(:run), token(entry)]
        rules << [parts.fetch(:any), token(entry)] if parts.fetch(:any)
        rules
      end

      def unique_name(taken, index)
        name = "flexr_multiline_#{index}"
        name += "_" while taken.include?(name)
        taken << name
        name
      end

      def token(entry) = mapped_token(entry.effect, DEFAULT_TOKENS, "")

      def state_name(name)
        name == :initial ? "root" : "flexr_#{name}"
      end
    end
  end
end
