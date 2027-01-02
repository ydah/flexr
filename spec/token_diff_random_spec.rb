# frozen_string_literal: true

require "flexr/source/semantic_diff"
require_relative "../tools/random_rules"

# Random rules, compared with every short input read by Ruby regexps.
RSpec.describe "token differences of random rules" do
  characters = %W[a b c \n]
  inputs = (0..3).flat_map { |length| characters.repeated_permutation(length).map(&:join) } +
    %w[é aé éa acca abac abaca bbcaa ccacc]

  around do |example|
    verbose = $VERBOSE
    $VERBOSE = nil # Random patterns repeat repetitions.
    example.run
  ensure
    $VERBOSE = verbose
  end

  def random_rules(random, mode = :longest)
    FlexrVerification::RandomRules.rules(random).map do |rule|
      source = rule.fetch("source")
      source = with_assertions(source, random) if mode == :first
      rule.merge("reject" => false, "source" => source)
    end
  end

  # Ordered programs also support lazy repetitions and assertions at any position.
  def with_assertions(source, random)
    source = "#{source}#{%w[a b [bc]].sample(random: random)}#{%w[*? +? ??].sample(random: random)}b" if random.rand(4).zero?
    before = ["", "", "\\A", "^", "(?<=a)", "(?<!b)", "(?<=^|c)"].sample(random: random)
    after = ["", "", "\\Z", "$", "(?=b)", "(?!b)", "(?=a|$)", "(?=ab?c)"].sample(random: random)
    "#{before}(?:#{source})#{after}"
  end

  # A small change of the rules, so that many pairs are equal or almost equal.
  def changed(rules, random)
    index = random.rand(rules.length)
    rule = rules[index]
    source = rule.fetch("source")
    change = case random.rand(6)
             when 0 then { "priority" => 1 - rule.fetch("priority").clamp(0, 1) }
             when 1 then { "followed_by" => rule.fetch("followed_by") ? nil : "b" }
             when 2 then { "source" => "(?:#{source})(?:|a)" }
             when 3 then { "source" => "(?:#{source})$" }
             when 4 then { "source" => "(?:#{source}|ab?)" }
             else { "source" => "(?:(?:#{source})|(?:#{source}))" }
             end
    rules.each_with_index.map { |other, number| number == index ? other.merge(change) : other }
  end

  def side(rules, kinds, mode)
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch if mode == :first
      rules.each_with_index do |rule, index|
        context = rule.fetch("followed_by")
        options = mode == :first ? {} : { priority: rule.fetch("priority") }
        rule(Regexp.new(rule.fetch("source")), emit: kinds[index], followed_by: context && Regexp.new(context), **options)
      end
      __flexr_config.options[:max_dfa_states] = mode == :first ? 200 : 60
      __flexr_config.options[:shortest_states] = [:initial] if mode == :shortest
    end
    Flexr::Source::SemanticDiff::Input.from_lexer(lexer).side(:initial)
  rescue Flexr::CompileError
    nil
  end

  # Ruby's own order of alternatives and repetitions decides the length.
  def first_match(rules, input, offset)
    rules.each_with_index do |rule, index|
      context = rule.fetch("followed_by")
      match = /\G(?:#{rule.fetch('source')})#{"(?=#{context})" if context}/.match(input, offset)
      return [index, match[0].length] if match && !match[0].empty?
    end
    nil
  end

  # The kind and the text of the token at each offset of an input.
  def read(rules, kinds, input, mode)
    cache = {}
    (0..input.length).map do |offset|
      candidates = FlexrVerification::RandomRules.candidates(rules, input, offset, cache)
      index, body = case mode
                    when :shortest then candidates.min_by { |rule, length, _| [length, -rules[rule].fetch("priority"), rule] }
                    when :longest then candidates.min_by { |rule, length, total| [-total, -rules[rule].fetch("priority"), rule, -length] }
                    else first_match(rules, input, offset)
                    end
      [kinds[index], input[offset, body]] if index
    end
  end

  # An editor export compares longest matches with first matches.
  { longest: 60, shortest: 60, first: 120, exported: 120 }.each do |mode, count|
    it "finds the shortest input that #{mode} matches read differently, or none" do
      modes = mode == :exported ? %i[longest first] : [mode, mode]
      statuses = Hash.new(0)
      count.times do |seed|
        random = Random.new(seed)
        left = random_rules(random, mode)
        left = left.map { |rule| rule.merge("priority" => 0) } if mode == :exported
        right = changed(left, random)
        kinds = Array.new(left.length) { |index| :"T#{index % 2}" }
        sides = [left, right].zip(modes).map { |rules, kind| side(rules, kinds, kind) }
        next unless sides.all?

        result = Flexr::Automaton::TokenDiff.compare(*sides, encoding: Encoding::UTF_8, limit: 5_000)
        statuses[result.status] += 1
        next if result.status == :inconclusive

        different = inputs.find { |input| read(left, kinds, input, modes.first) != read(right, kinds, input, modes.last) }
        if result.status == :equal
          expect([seed, left, right, different]).to eq([seed, left, right, nil])
        else
          expect([seed, different ? result.input.length <= different.length : result.input.length > 3]).to eq([seed, true])
          offset = result.input.byteslice(0, result.offset).length
          lexemes = [left, right].zip(modes).map { |rules, kind| read(rules, kinds, result.input, kind)[offset] }
          matches = [result.left, result.right].map { |match| match && [match.effect.token, result.input.byteslice(result.offset, match.length)] }
          expect([seed, matches]).to eq([seed, lexemes])
          expect(lexemes.uniq.size).to eq(2)
        end
      end
      expect(statuses.values_at(:equal, :different).min).to be >= 5
    end
    next if mode == :exported

    it "finds the rules that #{mode} matches select" do
      count.times do |seed|
        rules = random_rules(Random.new(seed + 1_000), mode)
        kinds = rules.each_index.to_a
        next unless (side = side(rules, kinds.map { |index| :"T#{index}" }, mode))

        selected = inputs.flat_map { |input| read(rules, kinds, input, mode).compact.map(&:first) }.uniq
        reachable = Flexr::Automaton::TokenDiff.reachable_rules(side, encoding: Encoding::UTF_8, limit: 5_000)
        (reachable - selected).each do |index| # A longer input selects this rule.
          other = side(rules, kinds.map { |kind| kind == index ? :OTHER : :"T#{kind}" }, mode)
          result = Flexr::Automaton::TokenDiff.compare(side, other, encoding: Encoding::UTF_8, limit: 5_000)
          next selected << index if result.status == :inconclusive # Without a proof, every rule counts as reachable.

          selected.concat(read(rules, kinds, result.input.to_s, mode).compact.map(&:first))
        end
        expect([seed, rules, reachable]).to eq([seed, rules, selected.uniq.sort])
      end
    end
  end

  it "finds the shortest text that two kinds match" do
    90.times do |seed|
      rules = random_rules(Random.new(seed + 2_000))
      kinds = Array.new(rules.length) { |index| :"T#{index % 2}" }
      next unless rules.length > 1 && (side = side(rules, kinds, :longest))

      shared = lambda do |input|
        (0..input.length).filter_map do |offset|
          lengths = FlexrVerification::RandomRules.candidates(rules, input, offset, {}).group_by { |index, _| kinds[index] }
          both = lengths.values.map { |found| found.map { |_, body, _| body } }.reduce(:&)
          [offset, both.min] if lengths.size == 2 && both.any?
        end
      end
      result = Flexr::Automaton::TokenDiff.overlap(side, tokens: %i[T0 T1], encoding: Encoding::UTF_8, limit: 5_000)
      next if result.status == :inconclusive

      expected = inputs.find { |input| shared.call(input).any? }
      expect([seed, result.status == :different]).to eq([seed, true]) if expected
      next if result.status == :equal

      expect([seed, result.input.length <= (expected&.length || 99)]).to eq([seed, true])
      found = [result.input.byteslice(0, result.offset).length, result.input.byteslice(result.offset, result.left.length).length]
      expect([seed, shared.call(result.input)]).to match([seed, include(found)])
    end
  end
end
