# frozen_string_literal: true

require "open3"
require "stringio"

RSpec.describe "stable firstmatch backend" do
  it "selects the first matching rule without an experimental opt-in" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a/) { emit :A }
      rule(/ab/) { emit :AB }
      rule(/b/) { emit :B }
    end
    ["ab", StringIO.new("ab")].each do |input|
      expect(lexer.new(input, chunk_size: 1).tokens).to eq([[:A, "a"], [:B, "b"]])
    end
    expect(lexer.compile!.diagnostics.map(&:code)).to include("FLEXR-W010")
  end

  it "keeps an earlier longer alternative eligible across chunk boundaries" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/abc|a/, emit: :WORD)
      rule(/./m, emit: :OTHER)
    end

    expected = [[:WORD, "abc"], [:WORD, "a"], [:OTHER, "b"]]
    expect(lexer.new("abcab").tokens).to eq(expected)
    [1, 2, 3].each do |chunk_size|
      input = StringIO.new("abcab")
      expect(lexer.new(input, chunk_size: chunk_size, retain_input: false).tokens).to eq(expected)
    end
  end

  it "tries the other ends of a body as Ruby does when its trailing context does not match" do
    source = <<~'SPEC'
      %backend firstmatch
      %%
      b+/b  emit :RUN
      (?:c|cc)/d  emit :SHORT_FIRST
      (?<name>é+)/é  emit :NAMED, captures[:name]
      [0-9]+/\.\.  emit :FROM
      (?m:.)  emit :OTHER
      %%
      class TrailingEnds < Flexr::Lexer
      end
    SPEC
    runner = <<~RUBY
      load ARGV.first
      require "stringio"
      input = "bbbccdééé12..1.b"
      whole = TrailingEnds.new(input).tokens
      stream = TrailingEnds.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens
      abort "stream differs" unless stream == whole
      print whole
    RUBY
    expected = [[:RUN, "bb"], [:OTHER, "b"], [:SHORT_FIRST, "cc"], [:OTHER, "d"], [:NAMED, "éé"], [:OTHER, "é"],
                [:FROM, "12"], [:OTHER, "."], [:OTHER, "."], [:OTHER, "1"], [:OTHER, "."], [:OTHER, "b"]]
    Dir.mktmpdir do |directory|
      path = File.join(directory, "ends.flexr")
      generated = File.join(directory, "ends.generated.rb")
      standalone = File.join(directory, "ends.standalone.rb")
      File.write(path, source)
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate
      [runtime_file(path), generated, standalone].each do |file|
        command = [RbConfig.ruby, "-Ku"]
        command.push("-I", File.expand_path("../lib", __dir__)) unless file == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file)
        expect(status).to be_success, stderr
        expect(stdout.force_encoding(Encoding::UTF_8)).to eq(expected.to_s)
      end
    end
  end

  it "does not keep the captures of an earlier token" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/(?<name>[a-z]+)=/) { emit :KEY, captures[:name] }
      rule(/[0-9]+/) { emit :NUMBER, captures }
      rule(/ /) { skip }
    end

    expected = [[:KEY, "a"], [:NUMBER, {}], [:KEY, "c"], [:NUMBER, {}]]
    expect(lexer.new("a=1 c=2").tokens).to eq(expected)
    expect(lexer.new(StringIO.new("a=1 c=2"), chunk_size: 1).tokens).to eq(expected)
  end

  it "gives assertions the text before the token in ASCII, other, and streamed input" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/\bif\b/, emit: :IF)
      rule(/(?<=\$)[a-z]+/, emit: :NAME)
      rule(/[a-z](?![a-z])/, emit: :LAST)
      rule(/(?:^|,)#/, emit: :MARK)
      rule(/(?m:.)/, emit: :OTHER)
    end

    input = "if xif $ab\n# #"
    expected = [[:IF, "if"], [:OTHER, " "], [:OTHER, "x"], [:OTHER, "i"], [:LAST, "f"], [:OTHER, " "], [:OTHER, "$"],
                [:NAME, "ab"], [:OTHER, "\n"], [:MARK, "#"], [:OTHER, " "], [:OTHER, "#"]]
    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new(input, max_lookahead_size: 8).tokens).to eq(expected)
    expect(lexer.new("#{input}é").tokens).to eq([*expected, [:OTHER, "é"]])
    expect(lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens).to eq(expected)
  end

  it "does not match the other bytes of a character whose first byte is an error" do
    [[/[^é]/], [/[^é]+/m], [/(?<character>[^é])/], [/[^é]/, /é+x/]].each do |patterns|
      lexer = Class.new(Flexr::Lexer) do
        backend :firstmatch
        patterns.each { |pattern| rule(pattern, emit: :OTHER) }
      end
      expected = [[:error, "\xC3"], [:error, "\xA9"], [:OTHER, "日"]]
      input = "é日"
      expect(lexer.new(input, error_mode: :token).tokens).to eq(expected)
      expect(lexer.new(input, error_mode: :token, max_steps: 100).tokens).to eq(expected)
      expect(lexer.new(StringIO.new(input), chunk_size: 1, error_mode: :token).tokens).to eq(expected)
      expect(lexer.new(input, error_mode: :token).then { |scanner| Array.new(3) { scanner.next_token(expect: %i[OTHER]) } }).to eq(expected)
    end
  end

  it "matches ^ and $ only at the ends of lines" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/^#/, emit: :HEAD)
      rule(/[a-z]+$/, emit: :LAST)
      rule(/[a-zé]+/, emit: :WORD)
      rule(/(?m:.)/, emit: :OTHER)
    end

    input = "#a b\n #c\n#é"
    expected = [[:HEAD, "#"], [:WORD, "a"], [:OTHER, " "], [:LAST, "b"], [:OTHER, "\n"], [:OTHER, " "], [:OTHER, "#"],
                [:LAST, "c"], [:OTHER, "\n"], [:HEAD, "#"], [:WORD, "é"]]
    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens).to eq(expected)
  end

  it "selects rules by the previous token when the same character comes again" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a/, after_token: [:B], emit: :AFTER)
      rule(/a/, emit: :A)
      rule(/b/, emit: :B)
    end

    expected = [[:A, "a"], [:A, "a"], [:B, "b"], [:AFTER, "a"], [:A, "a"], [:B, "b"]]
    expect(lexer.new("aabaab").tokens).to eq(expected)
    expect(lexer.new(StringIO.new("aabaab"), chunk_size: 1).tokens).to eq(expected)
  end

  it "reads the captures of a rule that matches a ligature under /i" do
    [/(?<ending>st)a?/i, /(?<first>\p{L}+)(?<last>st|1)/i].each do |pattern|
      lexer = Class.new(Flexr::Lexer) do
        backend :firstmatch
        rule(pattern) { emit :P, captures }
        rule(/./m, emit: :OTHER)
      end
      %W[ﬆ ﬆa stﬆ ﬆ1 aﬆ1\n].each do |input|
        streamed = lexer.new(StringIO.new(input), chunk_size: 1).tokens
        expect(lexer.new(input).tokens).to eq(streamed), "#{pattern.inspect} on #{input}"
        expect(lexer.new(input, max_steps: 1_000).tokens).to eq(streamed), "#{pattern.inspect} on #{input}"
        first = pattern.match(input) unless pattern.source.include?("\\p") # Its letters have one-to-one cases.
        expect(streamed.first).to eq([:P, first.named_captures(symbolize_names: true)]) if first&.begin(0)&.zero?
      end
    end
  end

  it "reads captures of the matched text, however the input continues" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/(?<name>a|ab)(?<rest>c?)/) { emit(:NAME, captures) }
      rule(/(?<word>b+)(?!c)/) { emit(:WORD, captures) }
      rule(/(?<last>[a-zé]+)$/) { emit(:LAST, captures) }
      rule(/(?m:.)/, emit: :OTHER)
    end

    input = "abc acbb\nxé"
    expected = [[:NAME, { name: "a", rest: "" }], [:OTHER, "b"], [:OTHER, "c"], [:OTHER, " "], [:NAME, { name: "a", rest: "c" }],
                [:WORD, { word: "bb" }], [:OTHER, "\n"], [:LAST, { last: "xé" }]]
    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens).to eq(expected)
  end

  it "tries every end of a body before its trailing context after the first token" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/(?<key>[ab]+)b[ab]/, followed_by: /\s|a/) { emit(:KEY, captures) }
      rule(/[a-z]+/, followed_by: ":", emit: :LABEL)
      rule(/(?m:.)/, emit: :OTHER)
    end

    input = " ababa x:x"
    expected = [[:OTHER, " "], [:KEY, { key: "aba" }], [:OTHER, " "], [:LABEL, "x"], [:OTHER, ":"], [:OTHER, "x"]]
    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new("#{input}é").tokens).to eq([*expected, [:OTHER, "é"]])
    expect(lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens).to eq(expected)
  end

  it "writes the tables of word boundaries once in generated lexers" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "words.flexr")
      rules = %w[if or end].map { |word| "\\b#{word}\\b  emit :#{word.upcase}" }
      File.write(path, "%backend firstmatch\n%%\n#{rules.join("\n")}\n(?m:.)  emit :OTHER\n%%\nclass SharedWords < Flexr::Lexer\nend\n")
      output = File.join(directory, "words.rb")
      Flexr::Generator.new(path, output: output).generate
      expect(File.size(output)).to be < 2_000_000

      runner = 'load ARGV.first; print SharedWords.new("if endif or\u00e9 end").tokens.map(&:first)'
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-w", "-I", File.expand_path("../lib", __dir__), "-e", runner, output)
      expect(status).to be_success, stderr
      expect(stderr).to be_empty
      expect(stdout).to eq([:IF, *[:OTHER] * 11, :END].to_s)
    end
  end

  [/[a-zé]+/, /\p{Ll}+/].each do |word|
    it "scans a long input without rereading the rest of it for each rule with #{word.inspect}" do
      lexer = Class.new(Flexr::Lexer) do
        backend :firstmatch
        rule(/\s+/) { skip }
        rule(/if(?![a-z])/, emit: :IF)
        rule(/(?<name>#{word})=/) { emit :KEY, captures[:name] }
        rule(word, emit: :WORD)
      end

      # Rereading makes this input take minutes.
      count = 5_000
      expected = [[:IF, "if"], [:WORD, "iffé"], [:KEY, "é"], [:WORD, "x"]] * count
      ["if iffé é=x\n", StringIO.new("if iffé é=x\n" * count)].zip([count, nil]).each do |input, repeat|
        expect(lexer.new(repeat ? input * repeat : input).tokens).to eq(expected)
      end
    end
  end

  it "does not count ordered instructions against the DFA state limit" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/abc|a/, emit: :WORD)
    end
    lexer.__flexr_config.options[:max_dfa_states] = 4

    expect(lexer.new(StringIO.new("abc"), chunk_size: 1).next_token).to eq([:WORD, "abc"])
  end

  it "returns a higher priority short branch without reading the rest of a possible longer branch" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a|a+z/, emit: :WORD)
    end

    input = StringIO.new("a" * 100)
    expect(lexer.new(input, chunk_size: 1, max_buffer_size: 2).next_token).to eq([:WORD, "a"])
  end

  it "keeps a greedy repeated group eligible across chunk boundaries" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a(?:bc)*/, emit: :WORD)
      rule(/./m, emit: :OTHER)
    end

    value = "abcbcx"
    expected = [[:WORD, "abcbc"], [:OTHER, "x"]]
    expect(lexer.new(value).tokens).to eq(expected)
    expect(lexer.new(StringIO.new(value), chunk_size: 1).tokens).to eq(expected)
  end

  it "stops a growing token at the token limit before filling the buffer" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a+/, emit: :WORD)
    end

    input = StringIO.new("a" * 20)
    expect { lexer.new(input, chunk_size: 2, max_token_size: 3, max_buffer_size: 5).next_token }
      .to raise_error(Flexr::Runtime::TokenTooLargeError)
  end

  it "checks a terminal line end without using the lookahead budget" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/(?:a\n|a)$/, emit: :LINE_END)
      rule(/./m, emit: :OTHER)
    end

    input = StringIO.new("a\nb")
    expect(lexer.new(input, chunk_size: 1, max_lookahead_size: 0).next_token).to eq([:LINE_END, "a"])
  end

  it "matches POSIX classes in binary input that has other bytes later" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      encoding Encoding::BINARY
      rule(/(?<word>[[:alpha:]]+)/) { emit :WORD, captures[:word] }
      rule(/[[:punct:]]/, emit: :MARK)
      rule(/\xff/n, emit: :BYTE)
    end
    input = "ab.\xFF".b
    expected = [[:WORD, "ab"], [:MARK, "."], [:BYTE, "\xFF".b]]
    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new(input, max_steps: 100).tokens).to eq(expected)
    expect(lexer.new(StringIO.new(input), chunk_size: 1).tokens).to eq(expected)
    expect(lexer.new(input).then { |scanner| Array.new(3) { scanner.next_token(expect: %i[WORD MARK BYTE]) } }).to eq(expected)
  end

  it "uses ordered alternatives and byte matches on binary streams" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      encoding Encoding::BINARY
      rule(/\xffab|\xff/n) { emit :WORD, text.bytes }
      rule(/./m) { emit :BYTE, text.bytes }
    end

    value = "\xffab\xfe".b
    expected = [[:WORD, [255, 97, 98]], [:BYTE, [254]]]
    expect(lexer.new(value).tokens).to eq(expected)
    expect(lexer.new(StringIO.new(value), chunk_size: 1).tokens).to eq(expected)
  end

  it "preserves native Unicode case-fold matches in ordinary firstmatch rules" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/(?i:ss)/, emit: :WORD)
      rule(/ﬁ/i, emit: :LIGATURE)
      rule(/./m, emit: :OTHER)
    end

    expected = [[:WORD, "ß".bytes], [:LIGATURE, "fi".bytes]]
    ["ßfi", StringIO.new("ßfi")].each do |input|
      tokens = lexer.new(input, chunk_size: 1).tokens.map { |type, lexeme| [type, lexeme.bytes] }
      expect(tokens).to eq(expected)
    end
  end

  it "tries rules that the next byte alone does not rule out" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/ß/i, emit: :SHARP_S)
      rule(/^#.*/, emit: :COMMENT)
      rule("if", emit: :IF)
      rule(/i(?=f)|[a-z]+/, emit: :WORD)
      rule(/./m, emit: :OTHER)
    end

    expected = [[:COMMENT, "#a"], [:OTHER, "\n"], [:SHARP_S, "ss"], [:OTHER, "#"], [:IF, "if"], [:WORD, "xif"], [:OTHER, "é"]]
    expect(lexer.new("#a\nss#ifxifé").tokens).to eq(expected)
  end

  it "keeps generated firstmatch behavior without an experimental option" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      output = File.join(directory, "lexer.rb")
      File.write(path, <<~RUBY)
        %backend firstmatch
        %%
        a|ab  emit :A
        b  emit :B
        c+|defg|de  emit :WORD
        %%
        class StableFirstmatchFixture < Flexr::Lexer
        end
      RUBY
      Flexr::Generator.new(path, output: output).generate
      klass = load_fixture(output)::StableFirstmatchFixture
      expect(klass.new("ab").tokens).to eq([[:A, "a"], [:B, "b"]])
      input = StringIO.new("defg")
      expect(klass.new(input, chunk_size: 1).next_token).to eq([:WORD, "defg"])
    end
  end
end
