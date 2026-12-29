# frozen_string_literal: true

require "stringio"

RSpec.describe "tagged capture scanning" do
  it "reads the captures of the selected body after probing a longer match" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<head>a)(?<word>a+)/) { emit :TAGGED, captures }
      rule(/a+b+c/, emit: :LONG)
      rule(/b+!/, emit: :REST)
    end
    input = StringIO.new("aaabbb!")

    expect(lexer.new(input, retain_input: false, chunk_size: 1).tokens).to eq(
      [[:TAGGED, {head: "a", word: "aa"}], [:REST, "bbb!"]]
    )
  end

  it "has no captures in a rule without groups after a token with captures" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<digits>[0-9]+)/) { emit :NUMBER, captures }
      rule(/[a-z]+/) { emit :WORD, captures }
    end

    expect(lexer.new("12ab").tokens).to eq([[:NUMBER, {digits: "12"}], [:WORD, {}]])
  end

  it "reads the captures of the winning pattern next to rules with conditions and trailing context" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/z$/, emit: :END)
      rule([/(?<first>\w)\w/, /(?<both>\w\w)/], followed_by: /\?/) { emit :ASKED, captures }
      rule([/(?<digits>[0-9]+)/, /(?<word>\w+)/]) { emit :WORD, captures }
      rule(/[? ]/, skip: true)
    end
    input = "ab? 12 abc?"
    expected = [[:ASKED, {first: "a"}], [:WORD, {digits: "12"}], [:WORD, {word: "abc"}]]

    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new(input, max_steps: 1_000).tokens).to eq(expected)
  end

  it "leaves the bytes after a repeated group out of its capture" do
    lexer = Class.new(Flexr::Lexer) { rule(/(?<letter>b)+cc?/) { emit :CAPTURE, captures } }

    expect(lexer.new("bbbcc").tokens).to eq([[:CAPTURE, {letter: "b"}]])
  end

  it "reads captures without backtracking if Ruby cannot match the regexp in linear time" do
    pattern = /(?<all>(?:(?:a|ab|b){1,2}|é){1,3}(?<last>c?))/
    expect(Regexp.linear_time?(pattern)).to be(false)
    lexer = Class.new(Flexr::Lexer) { rule(pattern) { emit :CAPTURE, captures } }

    expect(lexer.compile!.rules.first.tagged_capture_programs).to include(an_object_responding_to(:cursor))
    expect(lexer.new("ababéc").tokens).to eq([[:CAPTURE, {all: "ababéc", last: "c"}]])
  end

  it "delegates a capture and keeps the encoding of binary captures without backtracking" do
    child = Class.new(Flexr::Lexer) { rule(/./) { emit :CHILD } }
    lexer = Class.new(Flexr::Lexer) do
      rule(/<(?<body>(?:(?:a|ab|b){1,2}|é){1,3})(?<rest>c?)>/) { delegate child, capture: :body }
      rule(/!(?<absent>x)?(?:(?:a|ab|b){1,2}|é){1,3}c?/) { delegate(child, capture: :absent) || emit(:NONE, captures) }
      rule(/\((?<whole>(?:(?:a|ab|b){1,2}|é){1,3}c?)\)/) { delegate child, capture: :missing }
    end
    expect(lexer.compile!.rules.map(&:tagged_capture_programs)).to all(include(an_object_responding_to(:cursor)))
    expect(lexer.new("<éabc>").tokens).to eq([[:CHILD, "é"], [:CHILD, "a"], [:CHILD, "b"]])
    expect(lexer.new("!ab").tokens).to eq([[:NONE, { absent: nil }]])
    expect { lexer.new("(ab)").tokens }.to raise_error(ArgumentError, "unknown delegated capture :missing")

    binary = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      rule(/(?<bytes>(?:(?:a|a\xff|\xff){1,2}|b){1,3}c?)/n) { emit :BYTES, captures }
    end
    expect(binary.compile!.rules.first.tagged_capture_programs).to include(an_object_responding_to(:cursor))
    expect(binary.new("a\xffb".b).tokens).to eq([[:BYTES, { bytes: "a\xffb".b }]])
  end

  it "replays the selected body if a rule action changes the mutable input" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<left>ab|a)(?<right>[bc]?)/) do
        input.setbyte(1, "c".ord)
        emit :CAPTURE, captures
      end
    end

    expect(lexer.new(+"ab", freeze_input: false).next_token).to eq([:CAPTURE, {left: "a", right: "c"}])
  end

  it "replays the selected body if reading a stream exposes mutable input during scanning" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<left>ab|a)(?<right>[bc]?)/) { emit :CAPTURE, captures }
    end
    chunks = %w[a b !]
    stream = Object.new
    scanner = nil
    stream.define_singleton_method(:read) do |_size|
      scanner.input.setbyte(1, "c".ord) if chunks.one?
      chunks.shift
    end
    scanner = lexer.new(stream, chunk_size: 1)

    expect(scanner.next_token).to eq([:CAPTURE, {left: "a", right: "c"}])
  end

  it "uses replay and reports an informational diagnostic when tag registers exceed the limit" do
    groups = (1..64).map { |index| "(?<group_#{index}>a)" }
    pattern = Regexp.new(groups.push("(?<last>a)(?:(?:a|ab|b){1,2}|c){1,3}").join)
    lexer = Class.new(Flexr::Lexer) do
      rule(pattern) { emit :CAPTURE, captures.fetch(:last) }
    end

    expect(lexer.compile!.diagnostics).to include(have_attributes(
      code: "FLEXR-I005", severity: :info, note: "tagged DFA register limit exceeded"
    ))
    expect(lexer.new("a" * 66).next_token).to eq([:CAPTURE, "a"])
  end
end
