# frozen_string_literal: true

require_relative "../tools/random_rules"

# Answers about random automata, compared with every short input read by Ruby regexps.
RSpec.describe Flexr::Automaton::Analysis do
  inputs = (0..4).flat_map { |length| %W[a b c \n].repeated_permutation(length).map(&:join) }

  around do |example|
    verbose = $VERBOSE
    $VERBOSE = nil # Random patterns repeat repetitions.
    example.run
  ensure
    $VERBOSE = verbose
  end

  def dfa_of(rules)
    lexer = Class.new(Flexr::Lexer) do
      rules.each_with_index { |rule, index| rule(Regexp.new(rule.fetch("source")), emit: :"T#{index}", priority: rule.fetch("priority")) }
      __flexr_config.options[:max_dfa_states] = 60
    end
    lexer.compile!.machines.fetch(:initial).dfa
  rescue Flexr::CompileError
    nil
  end

  # Rules without trailing contexts and word boundaries.
  def random_dfas(count)
    count.times do |seed|
      rules = FlexrVerification::RandomRules.rules(Random.new(seed)).map { |rule| rule.merge("reject" => false, "followed_by" => nil) }
      next if rules.any? { |rule| rule.fetch("source").match?(/\\/) } || (dfa = dfa_of(rules)).nil?

      yield rules, dfa, seed
    end
  end

  # The indexes and lengths of the matches at an offset, where an anchor sees the whole input.
  def matches(rules, input, offset = 0)
    FlexrVerification::RandomRules.candidates(rules, input, offset, {}).map { |index, body, _| [index, body] }
  end

  it "finds each match length at each offset" do
    random_dfas(60) do |rules, dfa, seed|
      inputs.sample(40, random: Random.new(seed)).each do |input|
        (0...input.length).each do |offset|
          actual = described_class.dfa_match_lengths(dfa, input, offset: offset)
          expect([seed, input, offset, actual.uniq.sort]).to eq([seed, input, offset, matches(rules, input, offset).uniq.sort])
        end
      end
    end
  end

  it "finds the rules that can win, start with a byte, and match after more input" do
    random_dfas(60) do |rules, dfa, seed|
      winners = []
      following = Hash.new { |hash, index| hash[index] = [] }
      first = Hash.new { |hash, byte| hash[byte] = [] }
      inputs.each do |input|
        found = matches(rules, input)
        [found, matches(rules, input, 1)].each do |list|
          winners << list.min_by { |index, length| [-length, -rules[index].fetch("priority"), index] }&.first
        end
        found.each do |index, length|
          first[input.getbyte(0)] << index
          found.each { |other, more| following[index] << other if more > length }
        end
      end
      expect([seed, described_class.contextual_winners(dfa).sort]).to eq([seed, winners.compact.uniq.sort])

      compiled = rules.each_with_index.map { |rule, index| Flexr::IR::Rule.new(index: index, patterns: [Regexp.new(rule.fetch("source"))], states: []) }
      rows = described_class.first_rules(dfa, compiled)
      first.each { |byte, indexes| expect([seed, byte, indexes.uniq.sort - rows[dfa.ec[byte]]]).to eq([seed, byte, []]) }
      masks = described_class.following_rules(dfa)
      following.each { |index, others| expect([seed, index, others.uniq.sort.reject { |other| masks[index][other] == 1 }]).to eq([seed, index, []]) }
    end
  end

  it "finds shortest inputs" do
    random_dfas(60) do |rules, dfa, seed|
      next if rules.any? { |rule| rule.fetch("source").match?(/[$^]/) }

      whole = inputs.to_h { |input| [input, matches(rules, input).select { |_, length| length == input.length }.map(&:first).uniq] }
      shortest = whole.find { |_, indexes| indexes.any? }&.first
      expect([seed, described_class.shortest_input(dfa).length]).to eq([seed, shortest.length]) if shortest

      order = rules.each_index.sort_by { |index| [-rules[index].fetch("priority"), index] }
      ranked = whole.transform_values { |indexes| order & indexes }
      examples = described_class.shadowing_examples(dfa, dfa.rule_ids)
      expected = ranked.each_with_object({}) { |(input, (winner, *others)), found| others.each { |index| found[index] ||= [input.length, winner] } }
      expect([seed, examples.select { |_, (input, _)| input.length <= 4 }.transform_values { |input, winner| [input.length, winner] }]).to eq([seed, expected])
      examples.each_value { |(input, _)| expect(input).to match(/\A[\x20-\x7e]*\z/) }
    end
  end

  it "finds the shortest input where the second pattern matches more than the first" do
    pairs = 150.times.filter_map do |seed|
      random = Random.new(seed)
      first, other = Array.new(2) { FlexrVerification::RandomRules.nonempty_expression(random, 2) }
      second = ["(?:#{first})(?:#{other})?", "#{other}|#{first}", "(?:#{first}).?", other].sample(random: random)
      [first, second] if [first, second].none? { |source| source.match?(/\\|\^/) }
    end
    lengths = Hash.new(0)
    pairs.each do |sources|
      first, second = sources.map { |source| Flexr.compile_pattern(Regexp.new(source)) }
      rules = sources.map { |source| { "source" => source, "priority" => 0, "followed_by" => nil, "reject" => false } }
      expected = inputs.find do |input|
        found = matches(rules, input).group_by(&:first).transform_values { |list| list.map(&:last) }
        found.key?(0) && found[1]&.include?(input.length) && !found[0].include?(input.length)
      end
      actual = described_class.firstmatch_counterexample(first, second)
      expect([sources, actual && actual.length <= 4 ? actual.length : nil]).to eq([sources, expected&.length])
      lengths[expected&.length] += 1
    end
    expect(lengths.values_at(nil, 2, 3).min).to be >= 5
  end

  it "gives no counterexample for patterns that read more text than they match" do
    ahead, plain = [/a(?=b)/, /ab?/].map { |pattern| Flexr.compile_pattern(pattern) }
    expect(described_class.firstmatch_counterexample(ahead, plain)).to be_nil
    expect(described_class.firstmatch_counterexample(plain, ahead)).to be_nil
    expect(described_class.firstmatch_counterexample(Flexr.compile_pattern(/a/), plain)).to eq("ab")
  end

  it "lists the rules for each first character" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/if|do/, emit: :KEYWORD)
      rule(/[a-m]+/, emit: :LOW)
      rule("=", emit: :EQUAL)
      rule(/ß/i, emit: :SHARP) # Ruby also matches ss here.
      rule(/(?i:k)x/, emit: :KELVIN)
    end
    dfa = lexer.compile!.machines.fetch(:initial).dfa
    rows = described_class.first_rules(dfa, lexer.__flexr_rules)
    row = ->(text) { rows[dfa.ec[text.getbyte(0)]] }
    expect(%w[i d a k = s S z 0].to_h { |text| [text, row.call(text)] }).to eq(
      "i" => [0, 1, 3], "d" => [0, 1, 3], "a" => [1, 3], "k" => [1, 3, 4], "=" => [2, 3], "s" => [3], "S" => [3], "z" => [3], "0" => [3]
    )
  end

  it "tries a rule everywhere if only Ruby can say where it matches" do
    lexer = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      rule(/\u{e9}/, emit: :UTF8) # Ruby raises for binary text.
      rule(/a/n, emit: :A)
      rule(/b/, emit: :B)
      rule("c", emit: :C)
    end
    dfa = lexer.compile!.machines.fetch(:initial).dfa
    rows = described_class.first_rules(dfa, lexer.__flexr_rules, binary: true)
    expect(%w[a b c d].map { |text| rows[dfa.ec[text.getbyte(0)]] }).to eq([[0, 1], [0, 2], [0, 3], [0]])
    expect(described_class.first_rules(dfa, lexer.__flexr_rules)[dfa.ec[97]]).to eq([1])
  end

  it "lists one byte for each character class, printable bytes first" do
    letters = Flexr.compile_pattern(/[a-z]+[\n\t]/)
    expect(described_class.joint_byte_representatives(letters, letters)).to eq([97, 123, 0, 9, 11])
    line = Flexr.compile_pattern(/[a-z]+\z/)
    expect(described_class.joint_byte_representatives(line, line)).to eq([97, 123, 0, 10, 11])
  end

  it "repeats exactly the bytes that keep a state" do
    dfa = Flexr.compile_pattern(/"[^"\\é]*"|\d+|#[ab]*/)
    regions = Flexr::Automaton::Accel.extract(dfa)
    texts = regions.map do |region|
      expect(region.bytes).to eq((0..255).select { |byte| dfa.transition(region.state, byte) == region.state })
      expect((0..255).select { |byte| region.regexp.match?(byte.chr(Encoding::BINARY)) }).to eq(region.bytes)
      expect(region.utf8_regexp.nil?).to eq(region.bytes.max > 127)
      [region.bytes.size, region.utf8_regexp&.source]
    end
    expect(texts).to contain_exactly([126, '(?:[\x00-\x21\x23-\x5B\x5D-\x7F])+'], [10, '(?:[\x30-\x39])+'], [2, '(?:[\x61-\x62])+'])
    expect(Flexr::Automaton::Accel.region(dfa, dfa.start)).to be_nil

    lexer = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      rule(/a[\x00-\x7f]*/n, emit: :ASCII)
      rule(/b[\x00-\x80]*/n, emit: :HIGHER)
    end
    regions = Flexr::Automaton::Accel.extract(lexer.compile!.machines.fetch(:initial).dfa)
    expect(regions.to_h { |region| [region.bytes.size, region.utf8_regexp.nil?] }).to eq(128 => false, 129 => true)
    expect(regions.map { |region| region.regexp.match("\x00\x7f\x80\x81".b)[0].bytesize }).to contain_exactly(2, 3)
    expect(Flexr::Automaton::Accel.regexp_for([1, 2, 3, 5, 200, 255]).source).to eq('(?:[\x01-\x03\x05\xC8\xFF])+')
  end
end
