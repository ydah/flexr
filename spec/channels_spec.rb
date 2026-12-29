# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"

RSpec.describe "token channels" do
  it "hides trivia from the parser and preserves two-item array and yield tokens" do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :yield
      rule(/[ \t]+/, channel: :whitespace)
      rule(/#[^\n]*/, channel: :comment)
      rule(/\n+/, channel: :skip)
      rule(/[a-z]+/, emit: :IDENT)
    end

    input = "foo # note\nbar"
    parser = lexer.new(input)
    expect(parser.racc_next_token).to eq([:IDENT, "foo"])
    expect(parser.racc_next_token).to eq([:IDENT, "bar"])
    expect(parser.racc_next_token).to eq([false, "$end"])
    expect(lexer.new(input).each_token.map { |type, value| [type, value] })
      .to eq([[:IDENT, "foo"], [:IDENT, "bar"]])
    expect(lexer.new(input).tokens(channels: :all))
      .to eq([[:IDENT, "foo"], [:whitespace, " "], [:comment, "# note"], [:IDENT, "bar"]])
  end

  it "attaches located trivia to the next structured token including an EOF token" do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/#[^\n]*/, channel: :comment) { emit(:NOTE, text) }
      rule(/ +/, channel: :whitespace)
      rule(/\n/, skip: true)
      rule(/[a-z]+/, emit: :IDENT)
      on_eof { emit(:EOF, "") }
    end

    input = "# note\nfoo # tail"
    tokens = lexer.new(input, filename: "trivia.txt").tokens
    expect(tokens.map(&:type)).to eq(%i[IDENT EOF])
    comment = tokens.first.leading_trivia.fetch(0)
    expect([comment.type, comment.channel, comment.value]).to eq([:NOTE, :comment, "# note"])
    expect(comment.location).to have_attributes(filename: "trivia.txt", byte_begin: 0, byte_end: 6, line_begin: 1)
    expect(tokens.first.location).to have_attributes(byte_begin: 7, byte_end: 10, line_begin: 2)
    expect(tokens.first.leading_trivia).to be_frozen
    expect(tokens.first.with(value: "other").leading_trivia).to eq(tokens.first.leading_trivia)
    expect(tokens.last.leading_trivia.map(&:value)).to eq([" ", "# tail"])
    expect(lexer.new(input).tokens(channels: :all).map(&:channel))
      .to eq(%i[comment default whitespace comment default])
  end

  it "returns recovery tokens on the default channel when trivia raises a lexical error" do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/ +/, channel: :whitespace)
      rule("!", channel: :comment) { error!("invalid comment") }
    end

    token = lexer.new(" !", error_mode: :token).next_token
    expect(token).to have_attributes(type: :error, value: "!", channel: :default)
    expect(token.leading_trivia.map(&:value)).to eq([" "])
  end

  it "validates channel names and token collection modes" do
    expect do
      Class.new(Flexr::Lexer) { rule(/a/, channel: "comment") }
    end.to raise_error(Flexr::CompileError, /channel/)
    lexer = Class.new(Flexr::Lexer) { rule(/a/, emit: :A) }
    expect { lexer.new("a").tokens(channels: :unknown) }.to raise_error(ArgumentError, /channels/)
    expect(lexer.new("a").tokens(channels: :all)).to eq([[:A, "a"]])
  end

  it "uses explicit channels, priorities and action precedence in generated and standalone scanners" do
    source = <<~SPEC
      %%
      "#"  [channel: :comment] emit :comment
      ":"  [channel: :comment] emit(:COLON, text)
      "!"  [channel: :skip] raise "discarded action"
      "$"  skip
      "@"  [channel: :comment] emit :NOTE
      "x"  emit :WORD
      "x"  [channel: :comment, priority: 2] emit :comment
      %%
      class EvaluatedChannels < Flexr::Lexer
      end
    SPEC
    runner = 'load ARGV.fetch(0); puts JSON.generate(EvaluatedChannels.new("#:@!$x").tokens(channels: :all))'
    Dir.mktmpdir do |directory|
      path = File.join(directory, "evaluated-channels.flexr")
      File.binwrite(path, source)
      [false, true].each do |standalone|
        target = File.join(directory, "evaluated-channels-#{standalone}.rb")
        Flexr::Generator.new(path, output: target, options: { standalone: standalone }).generate
        command = [RbConfig.ruby]
        command << "-Ilib" unless standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, target)
        expect(status).to be_success, stderr
        expect(JSON.parse(stdout)).to eq([["comment", "#"], ["COLON", ":"], ["NOTE", "@"], ["comment", "x"]])
      end
    end
  end

  it "labels hidden rules in explain, DOT and both trace views" do
    source = <<~'SPEC'
      %emits WORD
      %%
      [#][^\n]*  [channel: :comment] emit :comment
      [a-z]+  emit :WORD
      %%
      class ChannelViews < Flexr::Lexer
      end
    SPEC
    Dir.mktmpdir do |directory|
      path = File.join(directory, "channels.flexr")
      File.binwrite(path, source)
      [["explain"], ["dot"], ["trace"], ["trace", "--input", "# hi"]].each do |command, *flags|
        output = StringIO.new
        errors = StringIO.new
        expect(Flexr::CLI.run([command, path, *flags], out: output, err: errors)).to eq(0), errors.string
        expect(output.string).to include("channel=:comment")
      end
      output = StringIO.new
      expect(Flexr::CLI.run(["check", path, "--format", "json"], out: output)).to eq(0)
      expect(JSON.parse(output.string)).to be_empty
    end
  end

  it "remaps only default-channel identifiers for runtime, generated and standalone lexers" do
    source = <<~'SPEC'
      %x annotation
      %keywords IDENT "if"
      IDENT [a-z]+
      %%
      "("  push :annotation
      <annotation>")"  pop
      <annotation>{IDENT}  emit :PLAIN_ANNOTATION
      <annotation>{IDENT}  [channel: :comment, priority: 2] emit :IDENT
      \s+  skip
      {IDENT}  emit :IDENT
      %%
      class ChannelledKeywords < Flexr::Lexer
      end
    SPEC
    runner = <<~RUBY
      load ARGV.first
      input = "(if) if"
      all = ChannelledKeywords.new(input).tokens(channels: :all)
      tokens = ChannelledKeywords.new(input).tokens
      parser = ChannelledKeywords.new(input)
      puts JSON.generate([all, tokens, parser.racc_next_token, parser.racc_next_token])
    RUBY
    Dir.mktmpdir do |directory|
      path = File.join(directory, "channel-keywords.flexr")
      generated = File.join(directory, "channel-keywords.generated.rb")
      standalone = File.join(directory, "channel-keywords.standalone.rb")
      File.binwrite(path, source)
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate

      [runtime_file(path), generated, standalone].each do |file|
        command = [RbConfig.ruby]
        command << "-Ilib" unless file == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file)
        expect(status).to be_success, stderr
        keyword = %w[IF if]
        expect(JSON.parse(stdout)).to eq([[%w[IDENT if], keyword], [keyword], keyword, [false, "$end"]])
      end
    end
  end

  it "requires keyword tables to target a default-channel rule" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, channel: :comment, emit: :IDENT)
      keywords %w[if], among: :IDENT
    end
    expect { lexer.compile! }.to raise_error(Flexr::CompileError) { |error|
      expect(error.diagnostic.code).to eq("FLEXR-E028")
      expect(error.diagnostic.note).to include('"if"')
    }
  end

  it "allows hidden rules to shadow default-channel keywords" do
    lexer = Class.new(Flexr::Lexer) do
      rule("if", channel: :comment, emit: :IDENT)
      rule(/[a-z]+/, emit: :IDENT)
      keywords %w[if], among: :IDENT
    end
    warning = lexer.compile!.diagnostics.find { |diagnostic| diagnostic.code == "FLEXR-W022" }
    expect(warning&.note).to include('"if"')
  end

  it "excludes hidden literals and identifier rules from keyword grouping suggestions" do
    source = <<~SPEC
      %%
      "if"  emit :IF
      "end"  emit :END
      [a-z]+  emit :IDENT
      %%
      class ChannelKeywordGrouping < Flexr::Lexer
      end
    SPEC
    Dir.mktmpdir do |directory|
      path = File.join(directory, "channel-keyword-grouping.flexr")
      variants = [source, source.sub("emit :IF", "[channel: :comment] emit :IF"),
                  source.sub("emit :IDENT", "[channel: :comment] emit :IDENT")]
      diagnostics = variants.map do |variant|
        File.binwrite(path, variant)
        output = StringIO.new
        expect(Flexr::CLI.run(["check", path, "--format", "json"], out: output)).to eq(0)
        JSON.parse(output.string).map { |diagnostic| diagnostic.fetch("code") }
      end
      expect(diagnostics.first).to include("FLEXR-I003")
      expect(diagnostics.drop(1).flatten).not_to include("FLEXR-I003")
    end
  end

  it "reconstructs generated inputs on runtime, generated and standalone streaming paths" do
    source = <<~'SPEC'
      %token_kind struct
      %%
      [#][^\n]*  [channel: :comment] emit :comment
      [ \t\n]+  [channel: :whitespace] emit :whitespace
      [a-z]+|é  emit :WORD
      %%
      class ChannelRoundTrip < Flexr::Lexer
      end
    SPEC
    compare = <<~RUBY
      require "json"
      require "stringio"
      load ARGV.first
      inputs = JSON.parse(ARGV.fetch(1))
      result = inputs.map do |input|
        all = ChannelRoundTrip.new(StringIO.new(input), retain_input: false, chunk_size: 1).tokens(channels: :all)
        visible = ChannelRoundTrip.new(StringIO.new(input), retain_input: false, chunk_size: 1).tokens
        [
          all.map { |token| [token.channel, token.value.bytes, token.location.byte_begin, token.location.byte_end] },
          visible.map { |token| [token.value.bytes, token.leading_trivia.map { |item| item.value.bytes }] }
        ]
      end
      puts JSON.generate(result)
    RUBY
    random = Random.new(31)
    substrings = ["ab", " c ", "é\t", "# note\n", "\n", " # é\n"].freeze
    inputs = ["", "# trailing é"] + Array.new(16) { Array.new(10) { substrings.sample(random: random) }.join }

    Dir.mktmpdir do |directory|
      spec = File.join(directory, "channel.flexr")
      generated = File.join(directory, "channel.generated.rb")
      standalone = File.join(directory, "channel.standalone.rb")
      File.binwrite(spec, source)
      Flexr::Generator.new(spec, output: generated).generate
      Flexr::Generator.new(spec, output: standalone, options: { standalone: true }).generate

      outcomes = [runtime_file(spec), generated, standalone].map do |path|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless path == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", compare, path, JSON.generate(inputs))
        expect(status).to be_success, stderr
        JSON.parse(stdout)
      end
      expect(outcomes.uniq.length).to eq(1)
      bytes = outcomes.first.map { |all, _visible| all.flat_map { |token| token.fetch(1) } }
      expect(bytes).to eq(inputs.map(&:bytes))
      outcomes.first.each do |all, visible|
        expect(visible.map(&:first)).to eq(all.select { |token| token.first == "default" }.map { |token| token.fetch(1) })
      end
    end
  end

  it "keeps trivia when an action drops, replaces, or rejects its token" do
    klass = Class.new(Flexr::Lexer) do
      token_kind :struct
      option :reject
      rule(/ +/, channel: :space)
      rule(/drop/) { emit(:DROP) && skip }
      rule(/twice/) { emit(:FIRST) && emit(:SECOND) }
      rule(/late/) { emit(:LATE) && reject! }
      rule(/#/, channel: :comment) { error!("bad comment") }
      rule(/[a-z]+/, emit: :WORD)
    end
    tokens = klass.new(" drop twice a # b", error_mode: :token).tokens

    expect(tokens.map { |token| [token.type, token.channel, token.leading_trivia.map(&:value)] }).to eq([
      [:SECOND, :default, [" ", " "]], [:WORD, :default, [" "]], [:error, :default, [" "]], [:WORD, :default, [" "]]
    ])
    expect { klass.new(" late").tokens }.to raise_error(Flexr::RejectAfterEffectError)
  end

  it "gives leading trivia to the first delegated token only" do
    child = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/[a-z]/, emit: :LETTER)
    end
    klass = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/ +/, channel: :space)
      rule(/<(?<body>[a-z]+)>/) { emit(:TAG) && delegate(child, capture: :body) }
    end
    tokens = klass.new(" <ab>").tokens

    expect(tokens.map { |token| [token.type, token.leading_trivia.size] }).to eq([[:LETTER, 1], [:LETTER, 0], [:TAG, 0]])
  end

  it "restores channels and nested trivia with Marshal" do
    klass = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/#[^\n]*/, channel: :comment)
      rule(/\s+/, channel: :space)
      rule(/[a-z]+/, emit: :NAME)
    end
    tokens = klass.new("# n\na b\n", filename: "x").tokens(channels: :all)
    restored = Marshal.load(Marshal.dump(tokens))

    expect(restored).to eq(tokens)
    expect(restored.map(&:channel)).to eq(%i[comment space default space default space])
    expect(restored[2].leading_trivia.map { |token| [token.channel, token.value] }).to eq([[:comment, "# n"], [:space, "\n"]])
    expect(restored).to all(be_frozen)
  end

  it "gives each token of a lexer without channels as a token or as the trivia of the next one" do
    build = lambda do |channels, reject|
      Class.new(Flexr::Lexer) do
        token_kind :struct
        rule(/ab|  /) { reject! } if reject
        rule(/a+/, emit: :WORD)
        rule(/b/, channel: channels ? :note : :default) { text == "b" && beginning_of_line? ? error!("b starts a line") : emit(:NOTE) }
        rule(/ +/, channel: channels ? :space : :default) { emit :SPACE }
        rule(/(?<digit>1)a?/, channel: channels ? :note : :default) { emit :DIGIT, captures[:digit] }
        rule(/\n/) do
          emit :LINE
          skip
        end
      end
    end
    lexers = [true, false].to_h { |reject| [reject, [build.call(false, reject), build.call(true, reject)]] }
    hidden = { NOTE: :note, SPACE: :space, DIGIT: :note }
    fields = ->(token) { [token.type, token.value, token.location.to_s] }
    inputs = (1..4).flat_map { |length| ["a", "b", " ", "1", "\n", "?"].repeated_permutation(length).map(&:join) }
    [true, false].product(inputs) do |reject, input|
      plain, lexer = lexers.fetch(reject)
      all = plain.new(input, error_mode: :token).tokens.map { |token| [*fields.call(token), hidden.fetch(token.type, :default)] }
      visible = all.slice_after { |token| token.last == :default }.select { |group| group.last.last == :default }
      visible = visible.map { |*trivia, token| [token, trivia] }

      scanned = lexer.new(input, error_mode: :token).tokens(channels: :all)
      expect(scanned.map { |token| [*fields.call(token), token.channel] }).to eq(all), input.inspect
      scanner = lexer.new(input, error_mode: :token)
      [lexer.new(input, error_mode: :token).tokens, Array.new(visible.length + 1) { scanner.next_token }.compact].each do |tokens|
        actual = tokens.map { |token| [[*fields.call(token), token.channel], token.leading_trivia.map { |trivia| [*fields.call(trivia), trivia.channel] }] }
        expect(actual).to eq(visible), input.inspect
      end
    end
  end

  it "collects structured tokens with trivia in batches as next_token returns them" do
    runtime = lambda do |name|
      Class.new(Flexr::Lexer) do
        backend(name)
        token_kind :struct
        keywords({ "if" => :IF }, among: :WORD) unless name == :firstmatch
        rule(/[a-z]+/, emit: :WORD)
        rule(/[A-Z]+/, channel: :note, emit: :WORD)
        rule(/[0-9]+/, emit: :NUMBER)
        rule(/[ é]+/, channel: :space)
        rule(/\n/, skip: true)
      end
    end
    generated = Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, <<~'FLEXR')
        %token_kind struct
        %keywords WORD "if" => :IF
        %%
        [a-z]+  emit :WORD
        [A-Z]+  [channel: :note] emit :WORD
        [0-9]+  emit :NUMBER, text.to_i
        [ é]+  [channel: :space] emit :space
        \n  skip
        %%
        class ChannelBatchLexer < Flexr::Lexer
        end
      FLEXR
      Flexr::Source.load_ruby(Flexr::Generator.new(path).generate)::ChannelBatchLexer
    end
    data = lambda do |token|
      [token.class, token.type, token.value, token.location, token.channel, token.leading_trivia.map(&data)]
    end
    input = "#{"if é NOTE\n ab  12" * 40}é ? X !!#{" ab\nif" * 40} é"

    [runtime.call(:auto), runtime.call(:firstmatch), generated].each do |lexer|
      separate = lexer.new(input, error_mode: :token)
      expected = []
      while (token = separate.next_token)
        expected << token
      end
      batched = lexer.new(input, error_mode: :token)
      calls = 0
      trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :execute && event.self.equal?(batched) }
      tokens = trace.enable(target_thread: Thread.current) { batched.tokens }

      expect(tokens.map(&data)).to eq(expected.map(&data))
      expect(tokens.find { |token| token.type == :error }.leading_trivia.map(&:value)).to eq(["é "])
      expect(calls).to be < 10
    end
  end
end
