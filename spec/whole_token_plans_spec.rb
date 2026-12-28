# frozen_string_literal: true

require_relative "../tools/random_rules"

# Plans that read a whole token with one regexp must agree with the automaton.
RSpec.describe "whole token plans" do
  around do |example|
    verbose = $VERBOSE
    $VERBOSE = nil # Random patterns repeat repetitions.
    example.run
  ensure
    $VERBOSE = verbose
  end

  def plans(encoding: Encoding::UTF_8, &rules)
    lexer = Class.new(Flexr::Lexer) { encoding(encoding) }
    lexer.class_eval(&rules)
    dfa = lexer.compile!.machines.fetch(:initial).dfa
    [Flexr::Automaton::Accel.whole_token_plans(dfa, lexer.__flexr_rules), dfa]
  end

  # The regexp source and the rule for each first byte that has a plan.
  def summary(**, &)
    plans(**, &).first&.each_with_index&.filter_map { |plan, byte| [byte.chr, [plan.regexp.source, plan.rule_index]] if plan }&.to_h
  end

  it "reads the longest match of random rules" do
    inputs = (1..5).flat_map { |length| %w[a b c].repeated_permutation(length).map(&:join) }
    planned = 0
    150.times do |seed|
      sources = FlexrVerification::RandomRules.rules(Random.new(seed)).map { |rule| rule.fetch("source") }
      next if sources.any? { |source| source.match?(/[\\^$]/) }

      found, dfa = plans { sources.each_with_index { |source, index| rule(Regexp.new(source), emit: :"T#{index}") } }
      inputs.each do |input|
        next unless (plan = found&.fetch(input.getbyte(0)))

        planned += 1
        index, length = Flexr::Automaton::Analysis.dfa_match_lengths(dfa, input).max_by { |rule, size| [size, -rule] }
        size = input[/\A#{plan.regexp}/]&.bytesize
        expect([seed, sources, input, size, plan.rule_index]).to eq([seed, sources, input, length, index || plan.rule_index])
      end
    end
    expect(planned).to be > 1_000
  end

  it "plans each first byte that leads to one rule" do
    rules = summary do
      rule(/[0-9]+(?:\.[0-9]+)?/, emit: :NUMBER)
      rule(/if|in/, emit: :KEYWORD)
      rule(/=/, emit: :EQUAL)
      rule(/=>/, emit: :ARROW)
      rule(/"[^"]*"/, emit: :STRING)
      rule(/;\x7f*/, emit: :SEMICOLON)
      rule(/\x7f/, emit: :DELETE)
    end
    number = ['[\x30-\x39][\x30-\x39]*(?:[\x2E](?:[\x30-\x39][\x30-\x39]*))?', 0]
    expect(rules).to eq(
      ("0".."9").to_h { |digit| [digit, number] }
        .merge("i" => ['[\x69](?:[\x66\x6E])', 1], ";" => ['[\x3B][\x7F]*', 5], "\x7F".b => ['[\x7F]', 6])
    )
    plan = plans { rule(/a/, emit: :A) }.first
    expect([plan.size, plan.frozen?, plan[97].frozen?, plan[97].regexp.frozen?]).to eq([256, true, true, true])
  end

  it "plans no token that depends on its context or that may be empty" do
    expect(summary { rule(/a/, emit: :A) }).to eq("a" => ['[\x61]', 0])
    [
      proc { rule(/b/, emit: :B, followed_by: /c/) },
      proc { rule(/^b/, emit: :B) },
      proc { rule(/b$/, emit: :B) },
      proc { rule(/(?<=c)b/, emit: :B) },
      proc { rule(/(?<name>b)/) { emit :B, captures[:name] } },
      proc { __flexr_config.options[:allow_empty_match] = rule(/b*/, emit: :B) || true }
    ].each do |rules|
      found = summary do
        rule(/a/, emit: :A)
        class_exec(&rules)
      end
      expect(found).to be_nil
    end
    expect(summary { rule(/é/, emit: :E) }).to be_nil
    expect(summary { rule(/aé|b/, emit: :E) }&.keys).to eq(["b"])
  end

  it "leaves long expressions and long chains to the automaton" do
    sizes = [31, 32, 33].map { |size| summary { rule(/x{#{size}}/, emit: :X) }&.keys }
    expect(sizes).to eq([["x"], ["x"], nil])
    # Every branch repeats the rest of the pattern, which doubles the expression.
    branches = (4..12).map { |size| summary { rule(/(?:a[bc]d|e[fg]h|i){#{size}}/, emit: :X) }&.values&.map { |source, _| source.bytesize }&.max }
    expect(branches.compact.max).to be <= 4096
    expect(branches.last).to be_nil
  end
end
