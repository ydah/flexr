# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"

RSpec.describe "regexp backreferences" do
  units = %W[a b A B x \u017f \u212a k K s S \u00df é É]
  utf8_inputs = [""] + (1..4).flat_map { |length| units.first(5).repeated_permutation(length).map(&:join) }
  utf8_inputs += units.repeated_permutation(2).map(&:join) + %w[abab aBAb xaxa ssss sSSs] + ["\u00df\u00df"]
  binary_units = ["a", "b", "A", "x", "\xe1", "\xc1"].map(&:b)
  binary_inputs = [""] + (1..4).flat_map { |length| binary_units.repeated_permutation(length).map { |input| input.join.b } }
  quote_source = %q{(?<q>["'])(?:\\\\.|(?!\k<q>).)*\k<q>}
  quote_inputs = [""] + (1..6).flat_map { |length| ["\"", "'", "\\", "a", "\n"].repeated_permutation(length).map(&:join) }

  def expect_same_language(source, options, encoding, inputs, limit: nil)
    regexp = Regexp.new(source, options)
    anchored = Regexp.new("\\A(?:#{regexp.source})\\z", regexp.options)
    dfa = Flexr.compile_pattern(regexp, encoding: encoding, options: { max_backreference_expansion: limit }.compact)
    expect(inputs.select { |input| dfa.accept?(input) }).to eq(inputs.grep(anchored)), "#{source} (#{encoding})"
  end

  def expect_unsupported(source, options = 0, help: nil, note: nil, limit: nil)
    expect { Flexr::Regexp::Parser.new(source, options: options, max_backreference_expansion: limit).parse }
      .to raise_error(Flexr::UnsupportedRegexpError) { |error|
        expect(error.diagnostic.code).to eq("FLEXR-E014"), source
        expect(error.diagnostic.help).to include(help) if help
        expect(error.diagnostic.note.to_s).to include(note), source if note
      }
  end

  it "expands a reference to a finite capture into the repeated captured strings" do
    [
      '(a|b)\1', '(a|ab)\1', '(a|b)x\1', '(a|b)\1\1', '(a|b)(x|a)\2\1', '(?:x(a|b))\1', '(a[ab]?)\1', '()\1a',
      '((a)|b)\1', '(a|b)\1+', '(a|b)(?:\1|x)', '(a|b)[ab]\1', '(a{1,2}|b)\1', '(a|b)(?=\1)\1',
      '(?<x>a|b)\k<x>', "(?<x>a|b)\\k'x'", '(a|b)\k<1>', '(a|b)\k<-1>', '(x)(a|b)\k<-1>\k<-2>'
    ].each do |source|
      expect_same_language(source, 0, Encoding::UTF_8, utf8_inputs)
    end
    expect_same_language('(\w)\1', 0, Encoding::UTF_8, utf8_inputs, limit: 64)
  end

  it "keeps the capture-site and reference-site case flags independent" do
    [
      '(?i:(a))\1', '(a)(?i:\1)', '(?i)(a)\1', '(?i:(a))(?i:\1)', '(a)(?i)\1', '(?i:(a|B))\1', '(a|B)(?i:\1)',
      '(?i)(a)(?-i:\1)', '(?i:(?<x>a))\k<x>', '(?<x>a)(?i:\k<x>)', '(?i:(a|x))(?i:\1)', '(k)(?i:\1)', '(s)(?i:\1)',
      '(?i:(k))\1', '(?i:(s))\1', '(é)\1', '(?i:(é))\1', '(a|b)\1(?i:\1)', '(?i:(a|b))(?-i:\1)(?i:\1)',
      '(?i:(a)(?-i:\1))', '(?i:(?-i:(a))\1)', '(?i)(a|B)(?-i)\1(?i)\1', '(?i:(a))(b)(?i:\2)\1'
    ].each do |source|
      expect_same_language(source, 0, Encoding::UTF_8, utf8_inputs)
    end
    ['(a)(?-i:\1)', '(?-i:(a))\1', '(a|b)\1(?-i:\1)', '(?-i:(a|B))(?-i:\1)\1'].each do |source|
      expect_same_language(source, Regexp::IGNORECASE, Encoding::UTF_8, utf8_inputs)
    end
  end

  it "matches captured bytes in binary regexps with either case flag" do
    ['(a|\xE1)\1', '(?i:(a|\xE1))\1', '(a|\xE1)(?i:\1)', '([\xC1\xE1])x\1'].each do |source|
      expect_same_language(source, Regexp::NOENCODING, Encoding::BINARY, binary_inputs)
    end
  end

  it "accepts the quoted-string rule over every short input" do
    expect_same_language(quote_source, 0, Encoding::UTF_8, quote_inputs)
  end

  it "rejects references that do not repeat one captured string from a bounded set" do
    help = 'rewrite rule(/(a|b)\1/) as rule(/(?:aa|bb)/)'
    [
      '(a)*\1', '(a)?\1', '(a){1,2}\1', '(a)|\1', '(?:(a)|b)\1', '\1(a)', '(a\1)', '(a+)\1', '(a*)\1', '(?=(a))a\1',
      '(a(?=b))\1', '(\b)a\1', '(^a)\1', '([^a])\1', '(\p{Alpha})\1', '([a-p][a-q])\1', '(a)(b\1)\2',
      '(?<x>a)(?<x>b)\k<x>', '(a)\2', '(a)\k<2>', '(a)\k<-2>', '(a)\k<x>', '(?<x>a)\1', '(é)(?i:\1)', '(a)\k<1+0>',
      '(a)\k<-0>', '(a)\k<0>', '((a)b)\1\2', '(a)\k', '(\w)\1'
    ].each do |source|
      expect_unsupported(source, help: help)
    end
  end

  it "limits each referenced capture to sixteen strings unless max_backreference_expansion raises it" do
    count = "a referenced capture can match more than 16 strings; option max_backreference_expansion:"
    expect_same_language('([a-p])\1', 0, Encoding::UTF_8, ["", "aa", "pp", "ap", "qq", "a"])
    expect_unsupported('([a-q])\1', note: count)
    expect_unsupported('(?i:(abcde))\1', note: count)
    expect_unsupported('([a-p][a-p])\1', note: count)
    expect_unsupported('(?i:(abcde))\1', note: "more than 31 strings", limit: 31)

    inputs = [""] + (1..2).flat_map { |length| %w[a b A B c].repeated_permutation(length).map(&:join) }
    inputs += %w[abcdeabcde ABCDEABCDE aBcDeaBcDe aBcDeabcde abcdeABCDE]
    expect_same_language('(?i:(abcde))\1', 0, Encoding::UTF_8, inputs, limit: 32)
    expect(Flexr.compile_pattern(/([a-p][a-p])\1/, options: { max_backreference_expansion: 256 }).accept?("apap"))
      .to be(true)
  end

  it "limits each captured string to 64 bytes" do
    bytes = "a referenced capture can match a string longer than 64 bytes"
    expect_same_language('(a{64}|b)\1', 0, Encoding::UTF_8, ["a" * 128, "a" * 127, "bb", "#{'a' * 64}b"])
    expect_same_language('(é{32})\1', 0, Encoding::UTF_8, ["é" * 64, "é" * 63])
    expect_same_language('(\xE1{64})\1', Regexp::NOENCODING, Encoding::BINARY, ["\xE1".b * 128, "\xE1".b * 127])
    expect_unsupported('(a{65}|b)\1', note: bytes, limit: 256)
    expect_unsupported('(é{33})\1', note: bytes, limit: 256)
    expect_unsupported('(?:x(a{1,40}))\1(b{30}(?:c|d{40}))\2', note: bytes, limit: 256)
  end

  it "keeps the hard limit on combined alternatives regardless of the option" do
    expect_same_language('([a-p])([a-p])\1\2', 0, Encoding::UTF_8, %w[abab apap abba ab aaaa])
    combined = "the referenced captures combine into more than 256 alternatives"
    expect_unsupported('([a-p])([a-p])(a|b)\1\2\3', note: combined)
    expect_unsupported('([a-p])([a-p])(a|b)\1\2\3', note: combined, limit: 256)
  end

  it "charges enumeration work before building a product" do
    # Each factor has 256 strings, so the rejected product would have 65,536 entries.
    work = "enumerating the referenced captures exceeds the work limit"
    expect_unsupported('((?:[a-o][a-q]|x)(?:[a-o][a-q]|x))\1', note: work, limit: 256)
    expect_unsupported('((?:(?:a|b|c|d){1,4}){1,1000})\1', limit: 256)
  end

  it "validates max_backreference_expansion in the DSL and static reader" do
    [0, 257, "16", 1.5, true].each do |value|
      expect { Class.new(Flexr::Lexer) { option max_backreference_expansion: value } }
        .to raise_error(ArgumentError, /max_backreference_expansion must be an Integer from 1 to 256/)
      source = "class L < Flexr::Lexer\noption max_backreference_expansion: #{value.inspect}\nrule(/a/, emit: :A)\nend\n"
      expect { Flexr::Source::PrismReader.new(source, path: "l.flexr.rb").read }
        .to raise_error(ArgumentError, /max_backreference_expansion/)
    end
    lexer = Class.new(Flexr::Lexer) do
      option :unicode, max_backreference_expansion: 32
      rule(/(?i:(abcde))\1/, emit: :PAIR)
    end
    expect(lexer.__flexr_config.options).to include(unicode: true, max_backreference_expansion: 32)
    expect(lexer.new("aBcDeaBcDe").tokens).to eq([[:PAIR, "aBcDeaBcDe"]])
    parsed = Flexr::Source::PrismReader.new(
      "class L < Flexr::Lexer\noption max_backreference_expansion: 32\nrule(/a/, emit: :A)\nend\n", path: "l.flexr.rb"
    ).read
    expect(parsed.config[:options]).to eq(max_backreference_expansion: 32)
  end

  it "applies max_backreference_expansion in check and explain" do
    Dir.mktmpdir("flexr-backreferences-") do |directory|
      path = File.join(directory, "lexer.flexr.rb")
      run = lambda do |*arguments|
        output = StringIO.new
        errors = StringIO.new
        status = Flexr::CLI.run(arguments, out: output, err: errors)
        [status, output.string + errors.string]
      end
      File.write(path, "class L < Flexr::Lexer\nrule(/(?i:(abcde))\\1/, emit: :PAIR)\nend\n")
      status, output = run.call("check", path, "--format", "json")
      expect(status).not_to eq(0)
      expect(output).to include("FLEXR-E014", "more than 16 strings")

      File.write(path, "class L < Flexr::Lexer\noption max_backreference_expansion: 32\n" \
                       "rule(/(?i:(abcde))\\1/, emit: :PAIR)\nrule(/(a|b)\\1/, emit: :PAIR)\nend\n")
      [%w[check], %w[check --eval], %w[explain], %w[explain --residuals], %w[explain --rule 0], %w[trace]].each do |command|
        status, = run.call(command.first, path, *command.drop(1))
        expect(status).to eq(0), command.join(" ")
      end
    end
  end

  it "does not offer capture removal when it would renumber a reference" do
    offsets = []
    Flexr::Regexp::Parser.new('(x)(a|b)\2', capture_offsets: offsets).parse
    expect(offsets).to eq([])

    offsets = []
    Flexr::Regexp::Parser.new('(x)(?<y>a|b)\k<y>', capture_offsets: offsets).parse
    expect(offsets).to eq([0])
  end

  it "keeps source locations of the expanded capture and reference" do
    ast = Flexr::Regexp::Parser.new('é(a|b)\1$').parse
    expect(ast.children.map(&:class)).to eq([Flexr::Regexp::AST::CodepointRange, Flexr::Regexp::AST::Alt,
                                              Flexr::Regexp::AST::Anchor])
    expect(ast.children.map(&:loc)).to eq([0...2, 2...9, 9...10])
    expect(ast.children.last.kind).to eq(:eol)
    expect(ast.children[1].children.map { |branch| branch.children.map(&:loc) }).to all(eq([2...7, 7...9]))
  end

  it "gives the same tokens, captures, and locations at runtime, generated, and standalone" do
    rules = <<~'RULES'
      rule(/(?<quote>["'])(?<body>[a-z]*)\k<quote>/) { emit :STRING, captures }
      rule(/(a|b)(?i:\1)/) { emit :PAIR, nil }
      rule(/(?i:(x))\1/) { emit :SAME_X, nil }
      rule(/./m) { emit :OTHER, nil }
    RULES
    input = %("ab"'c'"d'aAbBXXxXbA)
    expected = [
      ["STRING", { "quote" => '"', "body" => "ab" }, 0, 4], ["STRING", { "quote" => "'", "body" => "c" }, 4, 7],
      ["OTHER", nil, 7, 8], ["OTHER", nil, 8, 9], ["OTHER", nil, 9, 10], ["PAIR", nil, 10, 12],
      ["PAIR", nil, 12, 14], ["SAME_X", nil, 14, 16], ["OTHER", nil, 16, 17], ["OTHER", nil, 17, 18],
      ["OTHER", nil, 18, 19], ["OTHER", nil, 19, 20]
    ]
    expect(mode_tokens(rules, input)).to eq(Array.new(3, expected))
  end

  it "preserves the quote capture of the quoted-string rule in every mode and matches Ruby" do
    rules = <<~RULES
      option max_backreference_expansion: 32
      rule(/#{quote_source}/) { emit :STRING, captures }
      rule(/(?i:(?<p>abcde))\\k<p>/) { emit :PAIR, captures }
      rule(/./m) { emit :OTHER, nil }
    RULES
    input = %("a'b"'c"\\'d'"\\"x""\\\\"'unterminated\n"x"aBcDeaBcDe)
    anchored = Regexp.new("\\A(?:#{quote_source})\\z")
    tokens = mode_tokens(rules, input)
    expect(tokens.uniq.length).to eq(1)
    strings = tokens.first.select { |token| token.first == "STRING" }
    expect(strings.map { |_, value, first, last| [value, input.byteslice(first...last)] }).to eq(
      [[{ "q" => '"' }, %("a'b")], [{ "q" => "'" }, %('c"\\'d')], [{ "q" => '"' }, %("\\"x")],
       [{ "q" => '"' }, %("\\\\")], [{ "q" => '"' }, %("x")]]
    )
    tokens.first.each do |type, value, first, last|
      longest = (input.bytesize - first).downto(1).find { |length| anchored.match?(input.byteslice(first, length)) }
      expect(longest).to eq(type == "STRING" ? last - first : nil)
      expect(value).to eq("q" => anchored.match(input.byteslice(first...last))[:q]) if type == "STRING"
    end
    expect(tokens.first.last).to eq(["PAIR", { "p" => "aBcDe" }, input.bytesize - 10, input.bytesize])
  end

  it "applies max_backreference_expansion when firstmatch replays a vendored regexp" do
    rules = <<~'RULES'
      backend :firstmatch
      option max_backreference_expansion: 32
      rule(/(?<w>(?i:abcde))\k<w>\p{Alpha}/) { emit :WORD, captures }
      rule(/./m) { emit :OTHER, nil }
    RULES
    expected = [["WORD", { "w" => "aBcDe" }, 0, 11], ["OTHER", nil, 11, 12]]
    expect(mode_tokens(rules, "aBcDeaBcDex!")).to eq(Array.new(3, expected))
  end

  def mode_tokens(rules, input)
    Dir.mktmpdir("flexr-backreferences-") do |directory|
      path = File.join(directory, "lexer.flexr.rb")
      generated = File.join(directory, "lexer.generated.rb")
      standalone = File.join(directory, "lexer.standalone.rb")
      File.binwrite(path, "require \"flexr\"\nclass BackreferenceLexer < Flexr::Lexer\n" \
                          "token_kind :struct\n#{rules}end\n")
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate
      runner = <<~RUNNER
        require "json"
        require "stringio"
        load ARGV.fetch(0)
        tokens = BackreferenceLexer.new(StringIO.new(STDIN.read), chunk_size: 1).tokens.map do |token|
          [token.type, token.value, token.location.byte_begin, token.location.byte_end]
        end
        puts JSON.generate(tokens)
      RUNNER
      [path, generated, standalone].map do |file|
        command = [RbConfig.ruby]
        command << "-Ilib" unless file == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file, stdin_data: input)
        expect(status).to be_success, stderr
        JSON.parse(stdout)
      end
    end
  end
end
