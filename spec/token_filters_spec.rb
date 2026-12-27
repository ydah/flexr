# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"

RSpec.describe "previous-token rule filters" do
  parallel_ruby = RUBY_ENGINE == "ruby" && Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("4.0.6")

  source = <<~'SPEC'
    %%
    [ \t\n]+  skip
    \/\/[^\n]*  [channel: :comment] emit :comment
    [A-Za-z_]\w*  emit :IDENT
    \d+  emit :NUMBER
    "("  emit :LPAREN
    ")"  emit :RPAREN
    "="  emit :ASSIGN
    "/"  [after_token: [:IDENT, :NUMBER, :RPAREN, :REGEX]] emit :DIV
    \/(?:[^/\\\n]|\\.)+\/[a-z]*  [not_after_token: [:IDENT, :NUMBER, :RPAREN, :REGEX]] emit :REGEX
    %%
    class SlashLexer < Flexr::Lexer
    end
  SPEC

  inputs = [
    "a = b / c / d",
    "x = /a b/g\n(1) / 2 / 3",
    "/re/ / 2",
    "a // note\n/ 2 / 3",
    "(/x/)",
    "= / 1 / 2"
  ].freeze

  expected = [
    [%w[IDENT a], %w[ASSIGN =], %w[IDENT b], %w[DIV /], %w[IDENT c], %w[DIV /], %w[IDENT d]],
    [%w[IDENT x], %w[ASSIGN =], ["REGEX", "/a b/g"], %w[LPAREN (], %w[NUMBER 1], %w[RPAREN )],
     %w[DIV /], %w[NUMBER 2], %w[DIV /], %w[NUMBER 3]],
    [%w[REGEX /re/], %w[DIV /], %w[NUMBER 2]],
    [%w[IDENT a], %w[DIV /], %w[NUMBER 2], %w[DIV /], %w[NUMBER 3]],
    [%w[LPAREN (], %w[REGEX /x/], %w[RPAREN )]],
    [%w[ASSIGN =], ["REGEX", "/ 1 /"], %w[NUMBER 2]]
  ].freeze

  let(:lexer) do
    Class.new(Flexr::Lexer) do
      operands = %i[IDENT NUMBER RPAREN REGEX].freeze
      rule(/[ \t\n]+/, skip: true)
      rule(%r{//[^\n]*}, channel: :comment)
      rule(/[A-Za-z_]\w*/, emit: :IDENT)
      rule(/\d+/, emit: :NUMBER)
      rule("(", emit: :LPAREN)
      rule(")", emit: :RPAREN)
      rule("=", emit: :ASSIGN)
      rule("/", emit: :DIV, after_token: operands)
      rule(%r{/(?:[^/\\\n]|\\.)+/[a-z]*}, emit: :REGEX, not_after_token: operands)
    end
  end

  def symbolized(rows) = rows.map { |type, value| [type.to_sym, value] }

  it "selects division or regexp from the previous default-channel token without expect:" do
    inputs.zip(expected).each do |input, tokens|
      expect(lexer.new(input).tokens).to eq(symbolized(tokens)), input
    end
  end

  it "ignores skipped input and non-default channels when choosing the previous token" do
    all = lexer.new("a // note\n/ 2").tokens(channels: :all)
    expect(all.map(&:first)).to eq(%i[IDENT comment DIV NUMBER])
  end

  it "uses the same filters on the firstmatch backend" do
    firstmatch = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/[ \t\n]+/, skip: true)
      rule(/[a-z]+/, emit: :IDENT)
      rule(%r{/[^/\n]+/}, emit: :REGEX, not_after_token: :IDENT)
      rule("/", emit: :DIV, after_token: :IDENT)
    end
    expect(firstmatch.new("a / b / c").tokens).to eq([[:IDENT, "a"], [:DIV, "/"], [:IDENT, "b"], [:DIV, "/"], [:IDENT, "c"]])
    expect(firstmatch.new("/ b / c").tokens).to eq([[:REGEX, "/ b /"], [:IDENT, "c"]])
  end

  it "composes with parser expectations" do
    scanner = lexer.new("a / b")
    expect(scanner.next_token(expect: %i[IDENT])).to eq([:IDENT, "a"])
    expect(scanner.next_token(expect: %i[DIV REGEX])).to eq([:DIV, "/"])
    expect(scanner.next_token(expect: %i[IDENT])).to eq([:IDENT, "b"])
  end

  it "counts recovered error tokens as default-channel tokens" do
    tokens = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule("/", emit: :DIV, after_token: :error)
      rule("/", emit: :SLASH)
    end.new("a/?/", error_mode: :token).tokens
    expect(tokens).to eq([[:IDENT, "a"], [:SLASH, "/"], [:error, "?"], [:DIV, "/"]])
  end

  it "restores the previous token from checkpoints and resets it on seek" do
    scanner = lexer.new("a / b / c")
    scanner.next_token
    checkpoint = scanner.checkpoint
    first = [scanner.next_token, scanner.next_token]
    scanner.restore(checkpoint)
    expect([scanner.next_token, scanner.next_token]).to eq(first)
    expect(first).to eq([[:DIV, "/"], [:IDENT, "b"]])

    scanner.seek(2)
    expect(scanner.next_token).to eq([:REGEX, "/ b /"])
  end

  it "keeps streaming and push input identical to string input" do
    inputs.zip(expected).each do |input, tokens|
      streamed = lexer.new(StringIO.new(input), retain_input: false, chunk_size: 1).tokens
      pushed = lexer.push.then { |push| input.each_char.flat_map { |char| push.feed(char) } + push.finish }
      expect(streamed).to eq(symbolized(tokens)), input
      expect(pushed).to eq(symbolized(tokens)), input
    end
  end

  it "rejects malformed filters with FLEXR-E018" do
    [["IDENT", nil], [[], nil], [nil, [:IDENT, "x"]]].each do |after, not_after|
      expect do
        Class.new(Flexr::Lexer) { rule("/", emit: :DIV, after_token: after, not_after_token: not_after) }
      end.to raise_error(Flexr::CompileError) { |error| expect(error.diagnostic.code).to eq("FLEXR-E018") }
    end
  end

  it "does not report a rule as unreachable when it only loses to filtered rules" do
    filtered = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule("<", emit: :LT, after_token: :IDENT)
      rule("<", emit: :TAG)
    end
    plain = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule("<", emit: :LT)
      rule("<", emit: :TAG)
    end
    expect(filtered.compile!.diagnostics.map(&:code)).not_to include("FLEXR-W001")
    expect(plain.compile!.diagnostics.map(&:code)).to include("FLEXR-W001")
    expect(filtered.new("a<<").tokens).to eq([[:IDENT, "a"], [:LT, "<"], [:TAG, "<"]])
  end

  it "leaves lexers without filters on their existing scan paths" do
    plain = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule("/", emit: :DIV)
    end
    expect(plain.ancestors).not_to include(Flexr::Runtime::TokenFilters)
    expect(plain.__flexr_token_filters).to be_nil
    scanner = plain.new("a/b")
    scanner.tokens
    expect(scanner.instance_variable_defined?(:@__flexr_token_context)).to be(false)
    interpreter = scanner.instance_variable_get(:@interpreter)
    expect(interpreter.instance_variable_get(:@compiled)).to equal(plain.__flexr_runtime_compiled)
    expect(interpreter.singleton_class.include?(Flexr::Runtime::TokenFilters::FirstmatchRules)).to be(false)

    Dir.mktmpdir do |directory|
      path = File.join(directory, "plain.flexr")
      File.binwrite(path, "%%\n[a-z]+  emit :IDENT\n\"/\"  emit :DIV\n%%\nclass PlainSlash < Flexr::Lexer\nend\n")
      generated = Flexr::Generator.new(path).generate
      expect(generated).not_to include("token_filter")
      expect(generated).not_to include("token_context")
      standalone = Flexr::Generator.new(path, options: { standalone: true }).generate
      expect(standalone).not_to include("module TokenFilters")
      expect(standalone).not_to include("__flexr_token_filter_machine")
    end
  end

  it "relexes edits that change the previous token instead of reusing stale tokens" do
    snapshot = lexer.incremental("a / b / c")
    expect(snapshot.tokens.map(&:first)).to eq(%i[IDENT DIV IDENT DIV IDENT])
    edited = snapshot.relex(Flexr::Runtime::Edit.new(start_byte: 0, end_byte: 1, replacement: "="))
    expect(edited.tokens).to eq(lexer.new("= / b / c").tokens)
    expect(edited.tokens.map(&:first)).to eq(%i[ASSIGN REGEX IDENT])
    restored = edited.relex(Flexr::Runtime::Edit.new(start_byte: 0, end_byte: 1, replacement: "a"))
    expect(restored.tokens).to eq(lexer.new("a / b / c").tokens)
  end

  it "matches serial tokens on the parallel path", :requires_ractors do
    skip "requires CRuby 4.0.6 or newer" unless parallel_ruby

    lines = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule(/ +/, skip: true)
      rule("\n", emit: :NEWLINE)
      rule("/", emit: :DIV, after_token: %i[IDENT NEWLINE])
      rule(%r{/[^/\n]+/}, emit: :REGEX, not_after_token: %i[IDENT NEWLINE])
    end
    # Chunks start right after a NEWLINE token, but a worker sees no previous
    # token there and reads "/ b /" as a regexp until the coordinator rejoins.
    input = "/ b / c\n" * 500
    serial = lines.new(input).tokens
    expect(serial.count { |type, _| type == :DIV }).to eq(998)
    expect(Ractor).to receive(:new).at_least(:twice).and_call_original
    expect(lines.parallel_tokens(input, workers: 4, min_bytes: 0)).to eq(serial)
  end

  it "keeps runtime, generated and standalone lexers identical" do
    runner = <<~RUBY
      require "json"
      require "stringio"
      load ARGV.fetch(0)
      inputs = JSON.parse(ARGV.fetch(1))
      plain = inputs.map { |input| SlashLexer.new(input).tokens }
      streamed = inputs.map { |input| SlashLexer.new(StringIO.new(input), retain_input: false, chunk_size: 1).tokens }
      scanner = SlashLexer.new("a / b / c")
      scanner.next_token
      checkpoint = scanner.checkpoint
      first = [scanner.next_token, scanner.next_token]
      scanner.restore(checkpoint)
      resumed = [scanner.next_token, scanner.next_token]
      snapshot = SlashLexer.incremental("a / b / c")
      edited = snapshot.relex(Flexr::Runtime::Edit.new(start_byte: 0, end_byte: 1, replacement: "="))
      expect = SlashLexer.new("a / b").then { |lexer| [lexer.next_token(expect: %i[IDENT]), lexer.next_token(expect: %i[DIV REGEX])] }
      puts JSON.generate([plain, streamed, first, resumed, edited.tokens, expect])
    RUBY
    Dir.mktmpdir do |directory|
      path = File.join(directory, "slash.flexr")
      generated = File.join(directory, "slash.generated.rb")
      direct = File.join(directory, "slash.direct.rb")
      standalone = File.join(directory, "slash.standalone.rb")
      File.binwrite(path, source)
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: direct, options: { backend: :direct }).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate
      expect(File.read(generated)).to include("__flexr_token_filter_machine")

      runtime = File.join(directory, "runtime.rb")
      File.binwrite(runtime, Flexr::Source.ruby_source(path))
      outcomes = [runtime, generated, direct, standalone].map do |file|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless file == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file, JSON.generate(inputs))
        expect(status).to be_success, stderr
        JSON.parse(stdout)
      end
      expect(outcomes.uniq.length).to eq(1)
      plain, streamed, first, resumed, edited, expectation = outcomes.first
      expect(plain).to eq(expected)
      expect(streamed).to eq(expected)
      expect(resumed).to eq(first)
      expect(edited).to eq([%w[ASSIGN =], ["REGEX", "/ b /"], %w[IDENT c]])
      expect(expectation).to eq([%w[IDENT a], %w[DIV /]])
    end
  end

  it "shares generated filter views with Ractors" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "shared.flexr")
      File.binwrite(path, source.sub("SlashLexer", "SharedSlashLexer"))
      output = File.join(directory, "shared.rb")
      Flexr::Generator.new(path, output: output).generate
      klass = load_fixture(output)::SharedSlashLexer
      Flexr::Generated.shareable!(klass)
      expect(Ractor.shareable?(klass.__flexr_token_filters)).to be(true)
      worker = Ractor.new(klass) { |shared| shared.new("a / b / c").tokens + shared.new("/ b / c").tokens }
      result = worker.respond_to?(:value) ? worker.value : worker.take
      expect(result.map(&:first)).to eq(%i[IDENT DIV IDENT DIV IDENT REGEX IDENT])
    end
  end

  it "supports computed filters in the runtime DSL" do
    lexer = Class.new(Flexr::Lexer) do
      def self.operands = %i[IDENT]
      rule(/[a-z]+/, emit: :IDENT)
      rule(/ +/, skip: true)
      rule("/", emit: :DIV, after_token: operands)
      rule(%r{/[^/]+/}, emit: :REGEX, not_after_token: operands)
    end
    expect(kinds(lexer, "a / b / c")).to eq(%i[IDENT DIV IDENT DIV IDENT])
    expect(kinds(lexer, "/ b / c")).to eq(%i[REGEX IDENT])
  end

  def generate_static(body, **options)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "static.flexr")
      File.binwrite(path, "#{body}%%\nclass StaticFilters < Flexr::Lexer\nend\n")
      Flexr::Generator.new(path, options: options).generate
    end
  end

  def kinds(lexer, input, **) = lexer.new(input, **).tokens.map(&:first)

  it "applies previous-token filters to frozen direct input" do
    generated = generate_static(<<~SPEC, backend: :direct)
      %%
      "x"  emit :X
      "a"  [after_token: :X] emit :AFTER_X
      "a"  emit :OTHER
    SPEC
    namespace = Flexr::Source.load_ruby(generated)
    expect(kinds(namespace::StaticFilters, "axa")).to eq(%i[OTHER X AFTER_X])
  end

  it "rejects after_token: and not_after_token: on the same rule" do
    expect do
      Class.new(Flexr::Lexer) { rule("/", emit: :DIV, after_token: :IDENT, not_after_token: :NUMBER) }
    end.to raise_error(Flexr::CompileError, /after_token: and not_after_token:/) { |error|
      expect(error.diagnostic.code).to eq("FLEXR-E018")
    }
    body = "%%\n\"/\"  [after_token: :IDENT, not_after_token: :NUMBER] emit :DIV\n"
    expect { generate_static(body) }.to raise_error(Flexr::CompileError) { |error|
      expect(error.diagnostic.code).to eq("FLEXR-E018")
      expect(error.diagnostic.location).not_to be_nil
    }
  end

  it "reads nil as the start of input and keeps it apart from other and nil-typed tokens" do
    start = Class.new(Flexr::Lexer) do
      rule(/ +/, skip: true)
      rule(/[a-z]+/, emit: :IDENT)
      rule("=", emit: :ASSIGN)
      rule("~")
      rule("/", emit: :DIV, not_after_token: [nil, :ASSIGN])
      rule(%r{/[^/]+/}, emit: :REGEX, after_token: [nil, :ASSIGN])
    end
    expect(kinds(start, "/x/ a")).to eq(%i[REGEX IDENT])
    expect(kinds(start, "a = /x/")).to eq(%i[IDENT ASSIGN REGEX])
    expect(kinds(start, "a / b")).to eq(%i[IDENT DIV IDENT])
    # An action without emit: produces nil-typed tokens, which are not the start of input.
    expect(start.new("~ / a").tokens).to eq([[nil, "~"], [:DIV, "/"], [:IDENT, "a"]])

    only_later = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule("!", emit: :BANG, not_after_token: [nil])
      rule("!", emit: :START)
    end
    expect(kinds(only_later, "!a!")).to eq(%i[START IDENT BANG])
    namespace = Flexr::Source.load_ruby(generate_static("%%\n\"/\"  [after_token: [nil, :IDENT]] emit :DIV\n"))
    expect(namespace::StaticFilters.__flexr_rules.first.after_token).to eq([nil, :IDENT])
  end

  it "uses the token type after keyword reclassification" do
    keyword = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule(/[ \n]+/, skip: true)
      keywords %w[return], among: :IDENT
      rule("/", emit: :DIV, after_token: :IDENT)
      rule(%r{/[^/\n]+/}, emit: :REGEX, not_after_token: :IDENT)
    end
    expect(kinds(keyword, "a / b")).to eq(%i[IDENT DIV IDENT])
    expect(kinds(keyword, "a\nreturn /x/")).to eq(%i[IDENT RETURN REGEX])
  end

  it "uses the last token a delegated capture adds" do
    child = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule(" ", skip: true)
      rule("=", emit: :ASSIGN)
    end
    parent = Class.new(Flexr::Lexer) do
      rule(/\{(?<code>[^}]*)\}/) { delegate child, capture: :code }
      rule(/\[(?<code>[^\]]*)\]/) do
        delegate child, capture: :code
        emit :LIST
      end
      rule(/ +/, skip: true)
      rule(/\d+/, emit: :NUMBER)
      rule("/", emit: :DIV, after_token: %i[IDENT NUMBER LIST])
      rule(%r{/[^/\n]+/}, emit: :REGEX, not_after_token: %i[IDENT NUMBER LIST])
    end
    expect(kinds(parent, "{x =} / 2 /")).to eq(%i[IDENT ASSIGN REGEX])
    expect(kinds(parent, "{= x} / 2")).to eq(%i[ASSIGN IDENT DIV NUMBER])
    expect(kinds(parent, "[= =] / 2")).to eq(%i[ASSIGN ASSIGN LIST DIV NUMBER])
  end

  it "counts layout tokens and ignores newlines that indentation drops" do
    layout = Class.new(Flexr::Lexer) do
      indentation newline: :NEWLINE, indent: :INDENT, dedent: :DEDENT, brackets: ["()"]
      rule(/\n */, emit: :NEWLINE)
      rule(/ +/, skip: true)
      rule(/[a-z]+/, emit: :IDENT)
      rule("(", emit: :LPAREN)
      rule(")", emit: :RPAREN)
      rule("-", emit: :BULLET, after_token: %i[INDENT DEDENT])
      rule("-", emit: :MINUS)
      rule(/#![^\n]*/, emit: :SHEBANG, after_token: [nil])
      rule(/#[^\n]*/, skip: true)
      rule("/", emit: :DIV, after_token: %i[IDENT RPAREN])
      rule(%r{/[^/\n]+/}, emit: :REGEX, not_after_token: %i[IDENT RPAREN])
    end
    expect(kinds(layout, "a\n  - b\n- c\n")).to eq(%i[IDENT NEWLINE INDENT BULLET IDENT NEWLINE DEDENT BULLET IDENT NEWLINE])
    expect(kinds(layout, "a\n- b")).to eq(%i[IDENT NEWLINE MINUS IDENT])
    expect(kinds(layout, "a\n  # note\n  - b")).to eq(%i[IDENT NEWLINE INDENT BULLET IDENT DEDENT])
    expect(kinds(layout, "(a\n/ b)")).to eq(%i[LPAREN IDENT DIV IDENT RPAREN])
    expect(kinds(layout, "\n#!x\na")).to eq(%i[SHEBANG NEWLINE IDENT])
    expect(kinds(layout, "a\n#!x\n")).to eq(%i[IDENT NEWLINE])

    scanner = layout.new("a\n  - b")
    2.times { scanner.next_token }
    checkpoint = scanner.checkpoint
    rest = scanner.tokens
    expect(rest.map(&:first)).to eq(%i[INDENT BULLET IDENT DEDENT])
    expect(scanner.restore(checkpoint).tokens).to eq(rest)
  end

  it "starts pushed inputs without a previous token and restores the parent's on return" do
    stack = Class.new(Flexr::Lexer) do
      rule(/ +/, skip: true)
      rule(/\d+/, emit: :NUMBER)
      rule(/[a-z]+/, emit: :IDENT)
      rule("=", emit: :ASSIGN)
      rule("@") { push_input("/re/ =") }
      rule("%") { push_input("a") }
      rule("/", emit: :DIV, after_token: %i[IDENT NUMBER])
      rule(%r{/[^/\n]+/}, emit: :REGEX, not_after_token: %i[IDENT NUMBER])
    end
    expect(stack.new("a @ / 2").tokens).to eq([[:IDENT, "a"], [:REGEX, "/re/"], [:ASSIGN, "="], [:DIV, "/"], [:NUMBER, "2"]])
    expect(kinds(stack, "= % /x/")).to eq(%i[ASSIGN IDENT REGEX])
  end

  it "follows emit overrides and error callbacks" do
    renamed = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule(/ +/, skip: true)
      rule("/", emit: :DIV, after_token: %i[IDENT error])
      rule(%r{/[^/]+/}, emit: :REGEX, not_after_token: %i[IDENT error])
      define_method(:emit) { |type, value = text| super(type == :WORD ? :IDENT : type, value) }
    end
    expect(kinds(renamed, "a / b")).to eq(%i[IDENT DIV IDENT])

    plain = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule(/ +/, skip: true)
      rule("/", emit: :DIV, after_token: :IDENT)
      rule(%r{/[^/]+/}, emit: :REGEX, not_after_token: :IDENT)
    end
    skipped = plain.new("a ? / b /").tap { |scanner| scanner.on_error = ->(_) { :skip } }
    expect(skipped.tokens.map(&:first)).to eq(%i[IDENT DIV IDENT DIV])
    recovered = plain.new("a ? / b /").tap { |scanner| scanner.on_error = ->(_) { :token } }
    expect(recovered.tokens.map(&:first)).to eq(%i[IDENT error REGEX])

    Dir.mktmpdir do |directory|
      path = File.join(directory, "renamed.flexr")
      File.binwrite(path, <<~'SPEC')
        %%
        [a-z]+  emit :WORD
        [ ]+  skip
        "/"  [after_token: [:IDENT, :error]] emit :DIV
        \/[^/]+\/  [not_after_token: [:IDENT, :error]] emit :REGEX
        %%
        class RenamedSlash < Flexr::Lexer
          def emit(type, value = text) = super(type == :WORD ? :IDENT : type, value)
        end
      SPEC
      runner = 'load ARGV.fetch(0); lexer = RenamedSlash.new("a ? / b /"); lexer.on_error = ->(_) { :token }; ' \
               'puts JSON.generate([RenamedSlash.new("a / b").tokens, lexer.tokens])'
      [{}, { standalone: true }].each do |options|
        target = File.join(directory, "renamed#{options.size}.rb")
        Flexr::Generator.new(path, output: target, options: options).generate
        command = [RbConfig.ruby, "-rjson"]
        command.push("-I", File.expand_path("../lib", __dir__)) if options.empty?
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, target)
        expect(status).to be_success, stderr
        expect(JSON.parse(stdout)).to eq([[%w[IDENT a], %w[DIV /], %w[IDENT b]],
                                          [%w[IDENT a], %w[error ?], %w[DIV /], %w[IDENT b], %w[DIV /]]])
      end
    end
  end

  it "keeps filters out of DFA cache keys and Rouge exports" do
    Dir.mktmpdir do |directory|
      previous = Flexr.cache_dir
      Flexr.cache_dir = directory
      build = lambda do |filtered|
        Class.new(Flexr::Lexer) do
          rule(/[a-z]+/, emit: :IDENT)
          rule("/", emit: :DIV, **(filtered ? { after_token: :IDENT } : {}))
          rule(%r{/[a-z]+/}, emit: :REGEX, **(filtered ? { not_after_token: :IDENT } : {}))
        end
      end
      expect(build.call(false).new("/a/").tokens).to eq([[:REGEX, "/a/"]])
      expect(build.call(true).new("a/b/").tokens).to eq([[:IDENT, "a"], [:DIV, "/"], [:IDENT, "b"], [:DIV, "/"]])
      expect(build.call(false).new("a/b/").tokens).to eq([[:IDENT, "a"], [:REGEX, "/b/"]])
    ensure
      Flexr.cache_dir = previous
    end

    Dir.mktmpdir do |directory|
      path = File.join(directory, "rouge.flexr")
      File.binwrite(path, <<~SPEC)
        %%
        [a-z]+  emit :IDENT
        "/"  [after_token: :IDENT] emit :DIV
        %%
        class RougeSlash < Flexr::Lexer
        end
      SPEC
      err = StringIO.new
      expect(Flexr::CLI.run(["export", path, "--to", "rouge"], out: StringIO.new, err: err)).not_to eq(0)
      expect(err.string).to include("after_token: or not_after_token:")
    end
  end

  it "rejects previous-token types that declared emits leave out" do
    misspelled = Class.new(Flexr::Lexer) do
      emits :IDENT, :DIV
      rule(/[a-z]+/, emit: :IDENT)
      rule("/", emit: :DIV, after_token: %i[IDENT NUMBR])
    end
    expect { misspelled.compile! }.to raise_error(Flexr::CompileError, /:NUMBR/) { |error|
      expect(error.diagnostic.code).to eq("FLEXR-E018")
      expect(error.diagnostic.help).to include("emits")
    }
    body = "%emits IDENT DIV\n%%\n[a-z]+  emit :IDENT\n\"/\"  [not_after_token: :NUMBR] emit :DIV\n"
    expect { generate_static(body) }.to raise_error(Flexr::CompileError, /:NUMBR/) { |error|
      expect(error.diagnostic.location).not_to be_nil
    }

    builtins = Class.new(Flexr::Lexer) do
      emits :IDENT, :NL
      indentation newline: :NL, indent: :IN, dedent: :DE
      keywords %w[if], among: :IDENT
      rule(/[a-z]+/, emit: :IDENT)
      rule("\n", emit: :NL)
      rule("/", emit: :DIV, after_token: [nil, :error, :IN, :DE, :NL, :IF])
    end
    expect { builtins.compile! }.not_to raise_error
    undeclared = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule("/", emit: :DIV, after_token: :ANYTHING) { emit :DIV }
    end
    expect { undeclared.compile! }.not_to raise_error
  end

  it "warns when no previous token can make a filtered rule eligible" do
    trivia = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule(/#[^\n]*/, channel: :comment)
      rule("/", emit: :DIV, after_token: :comment)
      rule("/", emit: :SLASH)
    end
    warning = trivia.compile!.diagnostics.find { |diagnostic| diagnostic.code == "FLEXR-W027" }
    expect(warning).not_to be_nil
    expect(warning.message).to include('rule "/"', "after_token:")
    expect(warning.note).to include(":comment", "start of input", ":IDENT")

    exhaustive = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule("/", emit: :DIV, not_after_token: [nil, :IDENT, :DIV, :error])
    end
    expect(exhaustive.compile!.diagnostics.map(&:code)).to include("FLEXR-W027")

    open = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/) { emit :IDENT }
      rule("/", emit: :DIV, after_token: :NUMBER)
    end
    expect(open.compile!.diagnostics.map(&:code)).not_to include("FLEXR-W027")
    expect(trivia.new("a/").tokens).to eq([[:IDENT, "a"], [:SLASH, "/"]])
  end

  it "compares each lexical state after each previous token kind in flexr diff" do
    Dir.mktmpdir do |directory|
      left = File.join(directory, "left.flexr")
      right = File.join(directory, "right.flexr")
      body = <<~'SPEC'
        %%
        [a-z]+  emit :IDENT
        \d+  emit :NUMBER
        "/"  [after_token: OPERANDS] emit :DIV
        \/[^/]+\/  emit :REGEX
        %%
        class DiffFilters < Flexr::Lexer
        end
      SPEC
      File.binwrite(left, body.sub("OPERANDS", ":IDENT"))
      File.binwrite(right, body.sub("OPERANDS", "[:IDENT, :NUMBER]"))
      out = StringIO.new
      err = StringIO.new
      status = Flexr::CLI.run(["diff", left, right, "--format", "json"], out: out, err: err)
      expect(err.string).to be_empty
      expect(status).to eq(1)
      states = JSON.parse(out.string, symbolize_names: true).fetch(:states)
      expect(states.map { |entry| entry.fetch(:previous_token) }).to contain_exactly(
        { kind: "start" }, { kind: "token", token: "IDENT" }, { kind: "token", token: "NUMBER" }, { kind: "other" }
      )
      changed = states.select { |entry| entry.fetch(:status) == "different" }
      expect(changed.map { |entry| entry.fetch(:previous_token) }).to eq([{ kind: "token", token: "NUMBER" }])
      expect(changed.first).to include(input: "/")
      expect(changed.first[:right]).to include(length: 1, effect: hash_including(token: "DIV"))

      text = StringIO.new
      Flexr::CLI.run(["diff", left, right], out: text, err: err)
      expect(text.string).to include("state initial after :NUMBER:", "state initial at the start of input:")

      same = StringIO.new
      expect(Flexr::CLI.run(["diff", left, left], out: same, err: err)).to eq(0)
      ordered = StringIO.new
      expect(Flexr::CLI.run(["diff", left, right, "--backend", "firstmatch", "--format", "json"], out: ordered, err: err)).to eq(1)
      firstmatch = JSON.parse(ordered.string, symbolize_names: true).fetch(:states)
      expect(firstmatch.select { |entry| entry.fetch(:status) == "different" }.map { |entry| entry[:previous_token] })
        .to eq([{ kind: "token", token: "NUMBER" }])
    end
  end

  it "matches runtime selections in generated, standalone, streaming and push lexers" do
    child = <<~SPEC
      %%
      [a-z]+  emit :IDENT
      " "  skip
      "="  emit :ASSIGN
      %%
      class FilterChild < Flexr::Lexer
      end
    SPEC
    scenario = <<~'SPEC'
      %indentation newline: :NEWLINE, indent: :INDENT, dedent: :DEDENT, brackets: ["()"]
      %keywords IDENT "return"
      %%
      \n[ ]*  emit :NEWLINE
      [ ]+  skip
      [a-z]+  emit :IDENT
      \{(?<code>[^}]*)\}  delegate FilterChild, capture: :code
      "("  emit :LPAREN
      ")"  emit :RPAREN
      "-"  [after_token: [:INDENT, :DEDENT]] emit :BULLET
      "-"  emit :MINUS
      "/"  [after_token: [:IDENT, :RPAREN]] emit :DIV
      \/[^/\n]+\/  [not_after_token: [:IDENT, :RPAREN]] emit :REGEX
      %%
      require_relative "filter_child"
      class FilterScenario < Flexr::Lexer
      end
    SPEC
    scenario_inputs = ["a / b\nreturn /x/\n", "f\n  - (a\n/ b)\n- c", "{x =} /re/\n{= x} / c", "\n\nreturn /r/\nd / e"]
    runner = <<~RUBY
      require "json"
      require "stringio"
      load ARGV.fetch(0)
      inputs = JSON.parse(ARGV.fetch(1))
      result = inputs.map do |input|
        whole = FilterScenario.new(input).tokens
        streamed = FilterScenario.new(StringIO.new(input), retain_input: false, chunk_size: 1).tokens
        pushed = FilterScenario.push.then { |push| input.each_char.flat_map { |char| push.feed(char) } + push.finish }
        [whole, streamed, pushed]
      end
      puts JSON.generate(result)
    RUBY
    Dir.mktmpdir do |directory|
      child_path = File.join(directory, "filter_child.flexr")
      path = File.join(directory, "scenario.flexr")
      File.binwrite(child_path, child)
      File.binwrite(path, scenario)
      variants = [nil, {}, { backend: :direct }, { standalone: true }].each_with_index.map do |options, index|
        variant = File.join(directory, index.to_s)
        Dir.mkdir(variant)
        target = File.join(variant, "scenario.rb")
        if options
          Flexr::Generator.new(child_path, output: File.join(variant, "filter_child.rb"), options: options).generate
          Flexr::Generator.new(path, output: target, options: options).generate
        else
          File.binwrite(File.join(variant, "filter_child.rb"), Flexr::Source.ruby_source(child_path))
          File.binwrite(target, Flexr::Source.ruby_source(path))
        end
        [target, options&.key?(:standalone)]
      end
      outcomes = variants.map do |file, standalone|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file, JSON.generate(scenario_inputs))
        expect(status).to be_success, stderr
        JSON.parse(stdout)
      end
      expect(outcomes.uniq.length).to eq(1)
      outcomes.first.each { |whole, streamed, pushed| expect([streamed, pushed]).to eq([whole, whole]) }
      expect(outcomes.first.map { |whole, _, _| whole.map(&:first) }).to eq(
        [%w[IDENT DIV IDENT NEWLINE RETURN REGEX NEWLINE],
         %w[IDENT NEWLINE INDENT BULLET LPAREN IDENT DIV IDENT RPAREN NEWLINE DEDENT BULLET IDENT],
         %w[IDENT ASSIGN REGEX NEWLINE ASSIGN IDENT DIV IDENT],
         %w[RETURN REGEX NEWLINE IDENT DIV IDENT]]
      )
    end
  end

  it "scans in one batch and stops where only filtered rules could match" do
    body = <<~'RULES'
      %keywords IDENT "return"
      %%
      [a-z]+  emit :IDENT
      "/"([^/\n\\]|\\.)+"/"  [not_after_token: [:IDENT, :RPAREN, :REGEX]] emit :REGEX
      "/"  emit :DIV
      "("  emit :LPAREN
      ")"  emit :RPAREN
      "#"[a-z]*  [channel: :comment] emit :NOTE
      [ \n]+  skip
    RULES
    input = "a / b (/c d/ / e) / f #g\n/ return /h i/ / j return /k\\/l/\n" * 20
    collect = lambda do |scanner|
      tokens = []
      while (token = scanner.next_token)
        tokens << token
      end
      tokens
    end
    cursor = %i[@position @line @column @match_start @match_end @__flexr_token_context]
    %w[array struct].product(%w[table direct]).each do |kind, backend|
      lexer = Flexr::Source.load_ruby(generate_static("%token_kind #{kind}\n%backend #{backend}\n#{body}"))::StaticFilters
      batched, separate = Array.new(2) { lexer.new(input) }
      calls = Hash.new(0)
      trace = TracePoint.new(:call) { |event| calls[event.method_id] += 1 }
      tokens = trace.enable { batched.tokens(channels: :default) }

      expect(tokens).to eq(collect.call(separate).reject { |token| kind == "struct" && token.channel != :default })
      expect(cursor.map { |name| batched.instance_variable_get(name) }).to eq(cursor.map { |name| separate.instance_variable_get(name) })
      # A regexp literal may have no end, so only those need the scan that remembers failed attempts.
      expect(calls[:scan_one]).to eq(60)
      expect(tokens.map { |token| kind == "array" ? token : [token.type, token.value] }.first(16)).to eq(
        [[:IDENT, "a"], [:DIV, "/"], [:IDENT, "b"], [:LPAREN, "("], [:REGEX, "/c d/"], [:DIV, "/"], [:IDENT, "e"], [:RPAREN, ")"],
         [:DIV, "/"], [:IDENT, "f"], [:DIV, "/"], [:RETURN, "return"], [:REGEX, "/h i/"], [:DIV, "/"], [:IDENT, "j"], [:RETURN, "return"]]
      )
    end
  end

  it "reuses relexed tokens when the previous token converges" do
    snapshot = lexer.incremental("a / b / c / d / e")
    edited = snapshot.relex(Flexr::Runtime::Edit.new(start_byte: 4, end_byte: 5, replacement: "x"))
    expect(edited.tokens).to eq(lexer.new("a / x / c / d / e").tokens)
    expect(edited.tokens.first).to equal(snapshot.tokens.first)
    expect(edited.tokens.last).to equal(snapshot.tokens.last)

    keyword = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :IDENT)
      rule(/ +/, skip: true)
      keywords %w[return], among: :IDENT
      rule("/", emit: :DIV, after_token: :IDENT)
      rule(%r{/[^/\n]+/}, emit: :REGEX, not_after_token: :IDENT)
    end
    original = keyword.incremental("x / y / z")
    renamed = original.relex(Flexr::Runtime::Edit.new(start_byte: 0, end_byte: 1, replacement: "return"))
    expect(renamed.tokens).to eq(keyword.new("return / y / z").tokens)
    expect(renamed.tokens.map(&:first)).to eq(%i[RETURN REGEX IDENT])
  end
end
