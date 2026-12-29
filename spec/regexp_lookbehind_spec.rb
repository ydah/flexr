# frozen_string_literal: true

require "open3"
require "stringio"

RSpec.describe "regexp lookbehind" do
  it "agrees with Ruby on whole matches that use fixed-width assertions" do
    patterns = [
      /a(?<=a)b/, /a(?<!a)b/, /.(?<!a)b/m, /(?<=a)b/, /(?<!a)b/,
      /a(?:b(?<=ab)|a(?<!ab))/, /.(?<=é)b/m, /a\n(?<=\n)b/
    ]
    inputs = (0..4).flat_map { |size| %W[a b é \n].repeated_permutation(size).map(&:join) }

    patterns.each do |pattern|
      reference = Regexp.new("\\A(?:#{pattern.source})\\z", pattern.options)
      compiled = Flexr.compile_pattern(pattern)
      inputs.each do |input|
        expect(compiled.accept?(input)).to eq(reference.match?(input)), "#{pattern.inspect} on #{input.inspect}"
      end
    end
  end

  it "accepts a variable-width body that ends at the assertion position" do
    positive = Flexr.compile_pattern('[=(,] *(?<=[=(,] *)/x')
    negative = Flexr.compile_pattern('[=(,] *(?<![=(,] *)/x')

    expect(positive.accept?("=/x")).to be(true)
    expect(positive.accept?("=   /x")).to be(true)
    expect(negative.accept?("=   /x")).to be(false)
    expect(Flexr.compile_pattern('a+b(?<!a+)/x').accept?("aaab/x")).to be(true)
  end

  it "advances lookbehind over discarded bytes and skipped tokens" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[=(,]/, emit: :OPERATOR)
      rule(/ +/, skip: true)
      rule(pattern(regexp: '(?<=[=(,]\s*)/[^/]+/'), emit: :REGEXP)
      rule(/./m, emit: :OTHER)
    end

    io = StringIO.new("=   /a/  /b/")
    expect(lexer.new(io, chunk_size: 1, retain_input: false).tokens).to eq([
      [:OPERATOR, "="], [:REGEXP, "/a/"], [:OTHER, "/"], [:OTHER, "b"], [:OTHER, "/"]
    ])
  end

  it "gives the longest matches that Ruby finds, for text at once, token by token, and in parts" do
    rules = [
      [/(?<=ab)c+/], [/(?<=é.)a/], [/(?<=a[bc]a)b+/], [/(?<=\Aab|ca)b/], [/a(?<=ba)c*/], [/(?<=^b)c/], [/(?<=cc)a+/],
      [/[ab]+/, /(?<=bab)c/], [/[bc]+/, /(?<=a[bc]b)a/], [/./m]
    ]
    lexer = Class.new(Flexr::Lexer) do
      rules.each_with_index { |(pattern, following), index| rule(pattern, followed_by: following, emit: :"R#{index}") }
    end
    longest = lambda do |input, from|
      found = rules.each_with_index.flat_map do |(pattern, following), index|
        ((from + 1)..input.length).filter_map do |to|
          next unless /\G(?:#{pattern})(?=(?m:.{#{input.length - to}})\z)/.match?(input, from)

          [to + (following ? 1 : 0), -index, to] if following.nil? || /\G#{following}/.match?(input, to)
        end
      end
      _, index, to = found.max
      [:"R#{-index}", input[from...to]]
    end
    random = Random.new(1)

    400.times do
      input = Array.new(1 + random.rand(9)) { %W[a a b b c c é \n].sample(random: random) }.join
      expected = []
      expected << longest.call(input, expected.sum { |_, text| text.length }) until expected.map(&:last).join == input
      live = lexer.new(+input)
      stream = lexer.new(StringIO.new(input), chunk_size: 1 + random.rand(4), retain_input: false)
      expect([lexer.new(input.freeze).tokens, Array.new(expected.length) { live.next_token }, stream.tokens])
        .to all(eq(expected)), input.inspect
    end
  end

  it "starts each pushed source with empty history and restores the parent's history" do
    lexer = Class.new(Flexr::Lexer) do
      option :input_stack
      rule("!") do
        push_input(StringIO.new("xax"))
        emit :INCLUDE
      end
      rule(/(?<=a)x/, emit: :AFTER_A)
      rule(/(?<=!)x/, emit: :AFTER_INCLUDE)
      rule(/./, emit: :OTHER)
    end

    input = StringIO.new("!x")
    expect(lexer.new(input, chunk_size: 1, retain_input: false).tokens).to eq([
      [:INCLUDE, "!"], [:OTHER, "x"], [:OTHER, "a"], [:AFTER_A, "x"], [:AFTER_INCLUDE, "x"]
    ])
  end

  it "uses the same history for nested lookbehind and lookahead" do
    expect(Flexr.compile_pattern('xa(?<=(?<=x)a)b').accept?("xab")).to be(true)
    expect(Flexr.compile_pattern('a(?=(?<=a)b)b').accept?("ab")).to be(true)
    expect(Flexr.compile_pattern('a(?<=a(?=b))b').accept?("ab")).to be(true)
    expect(Flexr.compile_pattern('a(?<!a(?=b))[bc]').accept?("ac")).to be(true)
    expect(Flexr.compile_pattern('a(?<!a(?=b))[bc]').accept?("ab")).to be(false)
  end

  it "replays fixed-width Ruby lookbehind captures after the original bytes are discarded" do
    %i[table firstmatch].each do |mode|
      lexer = Class.new(Flexr::Lexer) do
        backend mode
        rule(/é/, skip: true)
        rule(/(?<=(?<prefix>é))(?<body>a)|(?<fallback>a)/) { emit :LETTER, captures }
      end

      io = StringIO.new("éaa")
      expect(lexer.new(io, chunk_size: 1, retain_input: false).tokens).to eq([
        [:LETTER, {prefix: "é", body: "a", fallback: nil}],
        [:LETTER, {prefix: nil, body: nil, fallback: "a"}]
      ])
    end
  end

  it "treats malformed bytes as occupied source positions during capture replay" do
    %i[table firstmatch].each do |mode|
      lexer = Class.new(Flexr::Lexer) do
        backend mode
        rule(/(?<=.)(?<after_character>a)|(?<other>a)/) { emit :LETTER, captures }
      end
      malformed = StringIO.new("\xffa".b)
      actual = lexer.new(malformed, chunk_size: 1, retain_input: false, error_mode: :token).tokens
      expect(actual.last).to eq([:LETTER, {after_character: nil, other: "a"}])
    end
  end

  it "keeps a lookbehind line anchor relative to the real end of the source" do
    %i[table firstmatch].each do |mode|
      lexer = Class.new(Flexr::Lexer) do
        backend mode
        rule(/(?<line>a)(?<=a$)|(?<other>a)/) { emit :LETTER, captures }
      end

      expect(lexer.new("a").tokens).to eq([[:LETTER, {line: "a", other: nil}]])
      malformed = StringIO.new("a\xff".b)
      actual = lexer.new(malformed, chunk_size: 1, retain_input: false, error_mode: :token).tokens
      expect(actual.first).to eq([:LETTER, {line: nil, other: "a"}])
    end
  end

  it "uses the caller's prefix when recognizing or seeking to a byte offset" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<=aa)b/, emit: :AFTER_A)
      rule(/./m, emit: :OTHER)
    end

    expect(lexer.recognizer.match("aab", 2)).to eq([:AFTER_A, 3])
    expect(lexer.recognizer.match("axb", 2)).to eq([:OTHER, 3])

    scan = lexer.new("aabab")
    scan.seek(2)
    bookmark = scan.checkpoint
    expect(scan.next_token).to eq([:AFTER_A, "b"])
    scan.seek(4)
    expect(scan.next_token).to eq([:OTHER, "b"])
    scan.restore(bookmark)
    expect(scan.next_token).to eq([:AFTER_A, "b"])
  end

  it "checks history through pattern algebra and trailing context" do
    lexer = Class.new(Flexr::Lexer) do
      command = pattern(regexp: '(?<=a+)b') & /[bc]/
      rule(pattern("a") + command, emit: :COMMAND)
      rule(/x/, followed_by: /(?<=x)y/, emit: :WITH_CONTEXT)
      rule(/./, emit: :OTHER)
    end

    expect(lexer.new(StringIO.new("abxy"), chunk_size: 1, retain_input: false).tokens)
      .to eq([[:COMMAND, "ab"], [:WITH_CONTEXT, "x"], [:OTHER, "y"]])
  end

  it "reflects edits to the retained prefix when the input string is live" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/(?<=a)b/, emit: :AFTER_A)
      rule(/./, emit: :OTHER)
    end

    input = +"ab"
    scan = lexer.new(input, freeze_input: false)
    expect(scan.next_token).to eq([:OTHER, "a"])
    input.setbyte(0, "x".ord)
    expect(scan.next_token).to eq([:OTHER, "b"])
  end

  it "runs firstmatch rules whose lookbehind is in a branch that never matches" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/(?<!a)[&&a-z]a|b/, emit: :B)
      rule(/./, emit: :OTHER)
    end

    ["ab", StringIO.new("ab")].each { |input| expect(lexer.new(input).tokens).to eq([[:OTHER, "a"], [:B, "b"]]) }
  end

  it "looks past the previous byte in generated scan loops when that byte does not decide the context" do
    Dir.mktmpdir("flexr-lookbehind-") do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, <<~'RUBY')
        %%
        (?<=ab)c  emit :AFTER_AB
        (?<=é)x   emit :AFTER_E
        \bz       emit :BOUNDARY
        (?m:.)    emit :OTHER
        %%
        class PreviousByte < Flexr::Lexer
        end
      RUBY
      scope = Module.new
      scope.module_eval(Flexr::Generator.new(path).generate, path)
      lexer = scope.const_get(:PreviousByte)

      # The bytes before the two z's end alike, but only é is a word character. The same holds for é and © before x.
      input = "abc bbc éx ©x éz ©z z" * 20
      kinds = %i[OTHER OTHER AFTER_AB OTHER OTHER OTHER OTHER OTHER OTHER AFTER_E OTHER OTHER OTHER OTHER
                 OTHER OTHER OTHER OTHER BOUNDARY OTHER BOUNDARY] * 20
      expect(lexer.new(input).tokens.map(&:first)).to eq(kinds)
      scanner = lexer.new(input)
      expect(Array.new(kinds.size) { scanner.next_token.first }).to eq(kinds)
      expect(lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens.map(&:first)).to eq(kinds)
    end
  end

  it "keeps variable-width lookbehind in generated and standalone lexers" do
    Dir.mktmpdir("flexr-lookbehind-") do |directory|
      spec = File.join(directory, "lexer.flexr")
      output = File.join(directory, "lexer.rb")
      File.write(spec, <<~RUBY)
        %%
        (?<=a[ ]+)b  emit :AFTER_A
        (?m:.)  skip
        %%
        class LookbehindFixture < Flexr::Lexer
        end
      RUBY
      program = <<~RUBY
        require "stringio"
        load ARGV.fetch(0)
        tokens = LookbehindFixture.new(StringIO.new("a    bb"), chunk_size: 1, retain_input: false).tokens
        abort tokens.inspect unless tokens == [[:AFTER_A, "b"]]
      RUBY
      [false, true].each do |standalone|
        Flexr::Generator.new(spec, output: output, options: { standalone: standalone }).generate
        _, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", program, output)
        expect(status).to be_success, stderr
      end
    end
  end
end
