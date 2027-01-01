# frozen_string_literal: true

require "flexr/export/regexp_source"
require_relative "../tools/random_rules"

RSpec.describe Flexr::Export::RegexpSource do
  def parse(source, options = 0)
    regexp = Regexp.new(source, options)
    Flexr::Regexp::Parser.new(regexp.source, options: regexp.options, encoding: Encoding::UTF_8).parse
  end

  def render(source, dialect = :onigmo) = described_class.new(dialect).render(parse(source))

  def longest_first(source)
    described_class.new(:onigmo).render(described_class.longest_first(parse(source)))
  end

  it "writes sets as the shorter of a class and a negated class" do
    set = ->(*ranges) { described_class.new(:onigmo).set(ranges) }
    expect(set.call([97, 97])).to eq("a")
    expect(set.call([46, 46])).to eq("\\.")
    expect(set.call([97, 98])).to eq("[ab]")
    expect(set.call([97, 99])).to eq("[a-c]")
    expect(set.call([99, 100], [97, 97], [98, 98], [102, 102])).to eq("[a-df]")
    expect(set.call([93, 93], [45, 45], [91, 92], [94, 94], [46, 46])).to eq("[\\-.\\[-\\^]")
    expect(set.call([0, 9], [11, 0x10ffff])).to eq("[^\\u{A}]")
    expect(set.call([0, 0x10ffff])).to eq("[\\u{0}-\\u{D7FF}\\u{E000}-\\u{10FFFF}]")
    expect(set.call([1, 0x10ffff])).to eq("[^\\u{0}]")
    expect(set.call([0, 0x10fffe])).to eq("[^\\u{10FFFF}]")
    expect(set.call([0, 97])).to eq("[\\u{0}-a]")
    expect { set.call }.to raise_error(described_class::Unrenderable, "empty character set")
    expect { set.call([0xd800, 0xdfff]) }.to raise_error(described_class::Unrenderable)
  end

  it "escapes only the characters that need it in each dialect" do
    text = "aZ_ ~\x1f\x7f$.@&-]^\u00ff\u0100é"
    expect(described_class.new(:onigmo).literal(text)).to eq("aZ_ ~\\u{1F}\\u{7F}\\$\\.@\\u{26}-\\]\\^\\u{FF}\\u{100}\\u{E9}")
    expect(described_class.new(:oniguruma).literal(text)).to eq("aZ_ ~\\x{1F}\\x{7F}\\$\\.@\\x{26}-\\]\\^\\x{FF}\\x{100}\\x{E9}")
    expect(described_class.new(:ecmascript).literal(text)).to eq("aZ_ ~\\x1F\\x7F\\x24\\.\\x40\\x26-\\]\\^\\xFF\\u{100}\\xE9")
    expect { described_class.new(:pcre) }.to raise_error(ArgumentError, "unknown regexp dialect :pcre")
  end

  it "writes the shortest repetition" do
    { "a*" => "a*", "a{0,}" => "a*", "a+" => "a+", "a{1,}" => "a+", "a?" => "a?", "a{0,1}" => "a?", "a{2,}" => "a{2,}", "a{3}" => "a{3}",
      "a{1,2}" => "a{1,2}", "a{0,2}" => "a{0,2}", "(?:ab)+" => "(?:ab)+", "[ab]+" => "[ab]+", "(?:a|b)c" => "(?:a|b)c", "(?<n>a|b)c" => "(?:a|b)c"
    }.each { |source, rendered| expect([source, render(source)]).to eq([source, rendered]) }
    expect { render("\\ba") }.to raise_error(described_class::Unrenderable, "WordBoundary")
  end

  it "matches the same texts as the parsed regexp" do
    verbose = $VERBOSE
    $VERBOSE = nil # Random patterns repeat repetitions.
    inputs = (0..3).flat_map { |length| %W[a b C \n é].repeated_permutation(length).map(&:join) }
    rendered = 400.times.count do |seed|
      source = FlexrVerification::RandomRules.expression(Random.new(seed))
      next if source.match?(/[\\^$]/)

      original, *others = [source, render(source), longest_first(source)].map { |text| Regexp.new("\\A(?:#{text})\\z") }
      others.each { |regexp| expect([source, inputs.grep(regexp)]).to eq([source, inputs.grep(original)]) }
      true
    end
    expect(rendered).to be > 100
  ensure
    $VERBOSE = verbose
  end

  it "tries the longest choice first and keeps the order of equal ones" do
    {
      "a|ab" => "ab|a", "a(?=bcd)|ab" => "ab|a(?=bcd)", "ab|ac|a" => "ab|ac|a", "|a" => "a|", "a|b?c" => "b?c|a", "ab|c+" => "c+|ab", "ab|c{0}d" => "ab|c{0}d",
      "ab|c{3}" => "c{3}|ab", "abc|d{1,2}|e{2,3}" => "abc|e{2,3}|d{1,2}", "a{2}|b{1,2}|cd" => "a{2}|cd|b{1,2}",
      "(?:a|ab)c" => "(?:ab|a)c", "(?:a|ab)+" => "(?:ab|a)+", "x(?<n>a|ab)" => "x(?:ab|a)", "ab|(?<n>cde)" => "cde|ab",
      "ab|(?:c{0})*" => "ab|(?:c{0})*", "a|(?:b|cd)(?:e|f)" => "(?:cd|b)(?:e|f)|a", "a{2,3}|(?:b|cde)" => "a{2,3}|cde|b"
    }.each { |source, sorted| expect([source, longest_first(source)]).to eq([source, sorted]) }
  end

  it "splits the context after a match from a regexp" do
    writer = described_class.new(:onigmo)
    split = lambda do |source|
      body, ahead = described_class.split_ahead(described_class.end_lookaheads(parse(source)))
      [(writer.render(body) if ahead.any?), ahead.map { |node| writer.lookahead(node).sub(/\[0-9A-Z_a-z.*\]/, "WORD") }.join]
    end
    {
      "a$" => ["a", "(?![^\\u{A}])"], "a\\z" => ["a", "(?![\\u{0}-\\u{D7FF}\\u{E000}-\\u{10FFFF}])"], "ab(?=c)(?!d|e)$" => ["ab", "(?=c)(?!d|e)(?![^\\u{A}])"],
      "(a|bc)\\b" => ["a|bc", "(?!WORD)"], "a\\B" => ["a", "(?=WORD)"], "-+\\b" => ["-+", "(?=WORD)"], "-\\B" => ["-", "(?!WORD)"],
      "a-?\\b" => [nil, ""], "[-a]\\b" => [nil, ""], "[-a]\\b(?!c)" => [nil, ""], "-a?\\b" => [nil, ""], "a1?\\b" => ["a1?", "(?!WORD)"], "a*\\b" => [nil, ""],
      "(?<n>a)\\b" => ["a", "(?!WORD)"], "b|a$" => [nil, ""], "a\\Z" => [nil, ""], "\\ba" => [nil, ""], "a" => [nil, ""],
      "a(?=[bc]*$)" => ["a", "(?=[bc]*(?![^\\u{A}]))"], "(?<n>a$|b)+(?!c)" => ["(?:a(?![^\\u{A}])|b)+", "(?!c)"]
    }.each { |source, parts| expect([source, split.call(source)]).to eq([source, parts]) }
  end

  it "joins neighboring ranges and leaves out surrogates" do
    expect(described_class.normalize([[5, 6], [1, 2], [3, 3], [8, 9], [5, 5], [0xd000, 0xe001]])).to eq([[1, 3], [5, 6], [8, 9], [0xd000, 0xd7ff], [0xe000, 0xe001]])
    expect(described_class.normalize([[1, 9], [2, 3]])).to eq([[1, 9]])
    expect(described_class.complement([[0, 0], [2, 0x10fffe]])).to eq([[1, 1], [0x10ffff, 0x10ffff]])
    expect(described_class.complement([])).to eq(described_class::ANY)
    expect([0, 1, 3, 4].map { |point| described_class.include?([[1, 3]], point) }).to eq([false, true, true, false])
  end
end
