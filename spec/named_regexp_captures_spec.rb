# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

RSpec.describe "named regexp captures" do
  it "captures fields from the lexeme selected by the DFA" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<whole>[0-9]+)\.(?<fraction>[0-9]+)/) do
        emit :FLOAT, [captures[:whole], captures[:fraction]]
      end
      rule(/ /, skip: true)
    end

    expect(lexer.new("12.34 5.6").tokens).to eq([[:FLOAT, %w[12 34]], [:FLOAT, %w[5 6]]])
  end

  it "returns nil for an optional group and does not reuse the previous capture" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[0-9]+(?<unit>[KM])?/) { emit :SIZE, captures[:unit] }
      rule(/ /, skip: true)
    end

    expect(lexer.new("12K 44").tokens).to eq([[:SIZE, "K"], [:SIZE, nil]])
  end

  it "gives the captures that Ruby finds in rules with lookahead and line anchors" do
    patterns = [
      /(?=(?<x>ab|a))a(?<y>b?)/, /(?<y>a)(?=(?<x>b|\n))/, /(?:^|c)(?<x>a)/, /(?:\A|c)(?<x>a)b*/,
      /(?<x>a.)(?!\n)/, /(?:^|(?<y>b))(?<x>a+)(?=(?<z>.))/, /(?<x>a+)(?:$|b)/
    ]
    inputs = (1..4).flat_map { |length| %W[a b c \n].repeated_permutation(length).map(&:join) }
    patterns.product(%i[table firstmatch]) do |pattern, name|
      lexer = Class.new(Flexr::Lexer) do
        backend name
        rule(pattern) { emit :MATCH, captures }
        rule(/./m, emit: :OTHER)
      end
      inputs.each do |input|
        expected = []
        position = 0
        while position < input.length
          match = pattern.match(input, position)
          match = nil unless match&.begin(0) == position
          expected << (match ? [:MATCH, match.named_captures(symbolize_names: true)] : [:OTHER, input[position]])
          position = match ? match.end(0) : position + 1
        end
        expect(lexer.new(input).tokens).to eq(expected), "#{pattern.inspect} with #{name} on #{input.inspect}"
        expect(lexer.new(StringIO.new(input), chunk_size: 1).tokens).to eq(expected), "#{pattern.inspect} with #{name} on #{input.inspect} in parts"
      end
    end
  end

  it "returns immutable values scoped to the current action" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<whole>a)(?<optional>b)?/) { emit :CAPTURE, captures }
      rule("!") { emit :PLAIN, captures }
      on_eof { emit :EOF, captures }
    end

    scanner = lexer.new("ab!")
    first = scanner.next_token.last
    expect(first).to eq({ whole: "a", optional: "b" })
    expect(first).to be_frozen
    expect(first.values).to all(be_frozen)
    expect(scanner.captures).to be_empty
    expect(scanner.tokens).to eq([[:PLAIN, {}], [:EOF, {}]])
  end

  it "uses the winning pattern and original body across streaming and action controls" do
    source = <<~RUBY
      %%
      ^(?<leading>ab)/(?<lookahead>,)  emit :WORD, [text, captures]
      (?'middle'ab)/(?<lookahead>,)  less(1) if text.start_with?("!"); emit :WORD, [text, captures]
      "!"  more
      [b, ]  skip
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    rows = outcomes(source, "ab, !ab,")
    expect(rows).to all(eq([["WORD", ["ab", { "leading" => "ab" }]], ["WORD", ["!a", { "middle" => "ab" }]]]))
  end

  it "uses the native firstmatch choice and the DFA's longest match otherwise" do
    source = <<~RUBY
      %%
      (?<part>a|ab)  emit :CAPTURE, captures[:part]
      "b"  emit :B
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expect(outcomes(source, "ab")).to all(eq([%w[CAPTURE ab]]))
    firstmatch = "%backend firstmatch\n#{source}"
    expect(outcomes(firstmatch, "ab")).to all(eq([%w[CAPTURE a], %w[B b]]))
  end

  it "keeps firstmatch alternate captures across one-byte chunks in every execution mode" do
    source = <<~RUBY
      %backend firstmatch
      %%
      (?<heading>^header)  emit :HEADING, captures[:heading]
      (?<long>abc)|(?<short>a)  emit :WORD, [captures[:long], captures[:short]]
      (?m:.)  emit :OTHER
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expected = [%w[HEADING header], ["WORD", ["abc", nil]], ["WORD", [nil, "a"]], %w[OTHER b]]
    expect(outcomes(source, "headerabcab")).to all(eq(expected))
  end

  it "replays only the selected rule's captures after applying expectations and priority" do
    source = <<~RUBY
      %%
      (?<head>a)/"b"  [emits: :CONTEXT, priority: 2] emit :CONTEXT, captures
      a(?<tail>b)  [emits: :PAIR, priority: 10] emit :PAIR, captures
      (?<whole>abc)  [emits: :LONG] emit :LONG, captures
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY
    requests = [%i[CONTEXT PAIR], [:CONTEXT], %i[CONTEXT PAIR LONG]]
    expected = [["PAIR", { "tail" => "b" }], ["CONTEXT", { "head" => "a" }], ["LONG", { "whole" => "abc" }]]

    %i[table direct].each do |backend|
      expect(outcomes(source, "abc", requests: requests, backend: backend)).to all(eq(expected))
    end
  end

  it "uses native firstmatch capture data for the first eligible pattern" do
    source = <<~RUBY
      %backend firstmatch
      %%
      (?<earlier>ab)  [emits: :EARLY] emit :EARLY, captures
      (?<later>a|ab)  [emits: :KEEP] emit :KEEP, captures
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expect(outcomes(source, "ab", requests: [[:KEEP]])).to all(eq([["KEEP", { "later" => "a" }]]))
  end

  it "clears captures and restores the direct scanner layout across state changes" do
    source = <<~RUBY
      %x inside
      %%
      (?<part>a)  push(:inside); emit :CAPTURE, captures
      <inside>"b"  pop; emit :PLAIN, captures
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expected = [["CAPTURE", { "part" => "a" }], ["PLAIN", {}]] * 2
    expect(outcomes(source, "abab", backend: :direct)).to all(eq(expected))
  end

  it "preserves captures for a rule that would otherwise use a whole-token plan" do
    lexer = Class.new(Flexr::Lexer) do
      accel :strscan
      rule(/(?<part>[a-z]+)/) { emit :WORD, captures[:part] }
    end

    expect(lexer.compile!.machines.fetch(:initial).whole_tokens).to be_nil
    expect(lexer.new("capture").tokens).to eq([[:WORD, "capture"]])
  end

  it "captures a value matched with vendored Unicode shorthands" do
    source = <<~'RUBY'
      %option unicode
      %%
      (?<digit>\d)  emit :DIGIT, captures[:digit]
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expect(outcomes(source, "١")).to all(eq([%w[DIGIT ١]]))
  end

  it "supports capture replay across duplicate names and inline regexp options" do
    source = <<~RUBY
      %%
      (?x)(?:(?<part>ab)|(?<part>(?i:C)))  emit :VALUE, captures[:part]
      " "  skip
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expect(outcomes(source, "ab c")).to all(eq([%w[VALUE ab], %w[VALUE c]]))
  end

  it "captures byte values in binary lexers" do
    source = <<~'RUBY'
      %encoding BINARY
      %%
      (?<part>[\xF0-\xFF])  emit :BYTE, captures[:part].bytes
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expect(outcomes(source, "\xFF".b)).to all(eq([["BYTE", [255]]]))
  end

  it "reads captures that Ruby cannot match in linear time in runtime, generated, and standalone lexers" do
    source = <<~RUBY
      %accel strscan
      %%
      (?<word>(?:(?:[a-z]|é|日本){1,2}|本){1,3})(?<suffix>!)?  emit :WORD, captures
      [ ]+  skip
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expected = [["WORD", {"word" => "日本é", "suffix" => "!"}], ["WORD", {"word" => "alpha", "suffix" => nil}]]
    %i[table direct].each do |backend|
      expect(outcomes(source, "日本é! alpha", backend: backend)).to all(eq(expected))
    end
  end

  it "keeps the binary encoding of an ASCII-only capture in all scanner modes" do
    source = <<~RUBY
      %encoding BINARY
      %%
      (?<letter>a)  emit :ENCODING, captures.fetch(:letter).encoding.name
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expect(outcomes(source, "a")).to all(eq([%w[ENCODING ASCII-8BIT]]))
  end

  it "reads the captures of the winning pattern within one rule" do
    lexer = Class.new(Flexr::Lexer) do
      backend :direct
      rule([/(?<first>ab)/, /(?<second>a)(?=c)/]) { emit :CAPTURE, captures }
      rule(/[!c]/, skip: true)
    end

    expected = [[:CAPTURE, {first: "ab"}], [:CAPTURE, {second: "a"}]]
    expect(lexer.new(StringIO.new("ab!ac"), chunk_size: 1).tokens).to eq(expected)
  end

  it "captures the body of the absence example" do
    source = <<~RUBY
      %%
      "<script>"(?<body>(?~"</script>"))"</script>"  emit :SCRIPT, captures[:body]
      %%
      class NamedCaptureLexer < Flexr::Lexer
      end
    RUBY

    expect(outcomes(source, "<script>é\n</script><script></script>"))
      .to all(eq([["SCRIPT", "é\n"], ["SCRIPT", ""]]))
  end

  it "uses Ruby's group choices when more than one partition fits the body" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<left>a|ab)(?<right>b?)/) { emit :CAPTURE, captures }
    end

    expect(lexer.new("ab").tokens).to eq([[:CAPTURE, { left: "a", right: "b" }]])
  end

  it "leaves captures nil in an absence branch with an empty DFA language" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/b(?<absent>(?~(?<excluded>a?)))|(?<present>b)/) { emit :CAPTURE, captures }
    end

    expect(lexer.new("b").tokens).to eq([[:CAPTURE, { absent: nil, excluded: nil, present: "b" }]])
  end

  it "requires runtimes loading an artifact with named captures to support them" do
    Dir.mktmpdir("flexr-capture-abi-") do |directory|
      path = File.join(directory, "lexer.flexr")
      generated = File.join(directory, "lexer.generated.rb")
      File.binwrite(path, <<~RUBY)
        %%
        (?<part>ab)  emit :VALUE, captures[:part]
        %%
        class NamedCaptureLexer < Flexr::Lexer
        end
      RUBY
      Flexr::Generator.new(path, output: generated).generate

      runner = <<~RUBY
        require "flexr"
        Flexr::Runtime.send(:remove_const, :Captures)
        begin
          load ARGV.fetch(0)
        rescue Flexr::CompileError => error
          puts error.diagnostic.code
          puts error.diagnostic.note
        end
      RUBY
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", runner, generated)
      expect(status).to be_success, stderr
      expect(stdout).to include("FLEXR-E020", "missing capabilities: captures")
    end
  end

  it "loads tagged standalone lexers alongside the installed runtime" do
    Dir.mktmpdir("flexr-tagged-standalone-") do |directory|
      lexers = %w[FirstTaggedLexer SecondTaggedLexer].map do |name|
        path = File.join(directory, "#{name}.flexr")
        standalone = File.join(directory, "#{name}.standalone.rb")
        File.binwrite(path, <<~RUBY)
          %%
          (?<head>a)(?<tail>b+)  emit :VALUE, captures
          %%
          class #{name} < Flexr::Lexer
          end
        RUBY
        Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate
        standalone
      end
      runner = <<~RUBY
        require "flexr"
        first, second = ARGV
        load first
        load second
        payload = [FirstTaggedLexer, SecondTaggedLexer].map { |lexer| lexer.new("abb").tokens }
        puts JSON.generate(payload)
      RUBY
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", runner, *lexers)
      expect(status).to be_success, stderr
      expect(JSON.parse(stdout)).to eq(Array.new(2, [["VALUE", { "head" => "a", "tail" => "bb" }]]))
    end
  end

  def outcomes(source, input, requests: nil, backend: nil)
    Dir.mktmpdir("flexr-captures-") do |directory|
      path = File.join(directory, "lexer.flexr")
      generated = File.join(directory, "lexer.generated.rb")
      standalone = File.join(directory, "lexer.standalone.rb")
      File.binwrite(path, source)
      options = backend ? { backend: backend } : {}
      Flexr::Generator.new(path, output: generated, options: options).generate
      Flexr::Generator.new(path, output: standalone, options: options.merge(standalone: true)).generate

      runner = <<~RUNNER
        require "json"
        require "stringio"
        load ARGV.fetch(0)
        STDIN.binmode
        requests = JSON.parse(STDIN.gets)
        input = STDIN.read
        make_lexer = -> { NamedCaptureLexer.new(StringIO.new(input), retain_input: false, chunk_size: 1) }
        tokens = if requests
          requests.map do |types|
            make_lexer.call.next_token(expect: types.map(&:to_sym))
          end
        else
          make_lexer.call.tokens
        end
        puts JSON.generate(tokens)
      RUNNER
      runtime = File.join(directory, "runtime.rb")
      File.binwrite(runtime, Flexr::Source.ruby_source(path))
      [runtime, generated, standalone].map do |file|
        command = [RbConfig.ruby]
        command << "-Ilib" unless file == standalone
        data = [JSON.generate(requests), input.b].join("\n")
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file, stdin_data: data, binmode: true)
        expect(status).to be_success, stderr
        JSON.parse(stdout)
      end
    end
  end
end
