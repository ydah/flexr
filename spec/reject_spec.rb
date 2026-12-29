# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"

RSpec.describe "reject!" do
  def lexer(&) = Class.new(Flexr::Lexer, &)

  it "runs the next-ranked candidate when the action rejects before any effect" do
    scanner = lexer do
      rule(/a+/) { text.bytesize > 2 ? reject! : emit(:RUN) }
      rule("aa", emit: :PAIR, priority: 1)
      rule("a", emit: :SINGLE)
      rule("!", emit: :BANG)
    end
    expect(scanner.new("aaa!").tokens).to eq([[:PAIR, "aa"], [:RUN, "a"], [:BANG, "!"]])
  end

  it "ranks candidates by total length, then priority, then rule order, and tries each once" do
    log = []
    scanner = lexer do
      rule(/a+/) do
        log << [:RUN, text]
        reject!
      end
      rule("aa", priority: 1) do
        log << [:PAIR, text]
        reject!
      end
      rule("a") do
        log << [:SINGLE, text]
        reject!
      end
    end
    expect(scanner.new("aaa", error_mode: :token).next_token).to eq([:error, "a"])
    expect(log).to eq([[:RUN, "aaa"], [:PAIR, "aa"], [:RUN, "aa"], [:RUN, "a"], [:SINGLE, "a"]])
  end

  it "keeps candidates within the rejected match, including trailing context" do
    ends = []
    scanner = lexer do
      rule(/ab/, followed_by: /cd/) do
        ends << [:BODY, byte_pos]
        reject!
      end
      rule(/abc/) do
        ends << [:ABC, byte_pos]
        emit :ABC
      end
      rule(/abcde/) do
        ends << [:LONG, byte_pos]
        emit :LONG
      end
      rule(/[a-z]/, emit: :LETTER)
    end
    expect(scanner.new("abcd").tokens).to eq([[:ABC, "abc"], [:LETTER, "d"]])
    expect(ends).to eq([[:BODY, 2], [:ABC, 3]])
  end

  it "rejects only before effects and never runs the rest of the action" do
    after = []
    effects = {
      "emit" => proc { emit :A },
      "begin_state" => proc { begin_state :other },
      "push" => proc { push :other },
      "less" => proc { less 1 },
      "more" => proc { more }
    }
    effects.each do |name, effect|
      scanner = lexer do
        state(:other) { rule(/./, emit: :OTHER) }
        rule(/aa/) do
          instance_exec(&effect)
          reject!
          after << name
        end
        rule("a", emit: :A)
      end
      expect { scanner.new("aa").tokens }.to raise_error(Flexr::Runtime::RejectError) { |error|
        expect(error.code).to eq("FLEXR-E013")
        expect(error.message).to include(name)
      }
    end
    expect(after).to be_empty

    reads = lexer do
      rule(/aa/) do
        skip
        reject! if text == "aa" && lineno == 1 && captures.empty?
        after << :unreachable
      end
      rule("a", emit: :A)
    end
    expect(reads.new("aa").tokens).to eq([[:A, "a"], [:A, "a"]])
    expect(after).to be_empty
  end

  it "falls back to unmatched input after the last candidate" do
    scanner = lexer do
      rule(/a+/) { reject! }
      rule("b", emit: :B)
    end
    expect(scanner.new("aab", error_mode: :token).tokens).to eq([[:error, "a"], [:error, "a"], [:B, "b"]])
    expect { scanner.new("ab").tokens }.to raise_error(Flexr::LexError) { |error| expect(error.byte_pos).to eq(0) }

    located = lexer do
      token_kind :struct
      rule(/a+\n?/) { reject! }
      rule("b", emit: :B)
    end
    tokens = located.new("ab\naab", error_mode: :token).tokens.reject { |token| token.type == :error && token.value == "\n" }
    expect(tokens.map { |token| [token.type, token.location.line_begin, token.location.column_begin] })
      .to eq([[:error, 1, 1], [:B, 1, 2], [:error, 2, 1], [:error, 2, 2], [:B, 2, 3]])
  end

  it "applies parser expectations and previous-token filters to candidates" do
    expected = lexer do
      rule(/ab/) { reject! }
      rule(/a/, emit: :A)
      rule(/a/, emit: :OTHER)
      rule(/b/, emit: :B)
    end
    scanner = expected.new("ab")
    expect(scanner.next_token(expect: %i[OTHER])).to eq([:OTHER, "a"])

    filtered = lexer do
      rule(%r{/[a-z]+/}) { reject! }
      rule("/", emit: :DIV, after_token: :IDENT)
      rule("/", emit: :SLASH)
      rule(/[a-z]+/, emit: :IDENT)
    end
    expect(filtered.new("/x/").tokens).to eq([[:SLASH, "/"], [:IDENT, "x"], [:DIV, "/"]])
  end

  it "uses the channel, keywords, and token type of the rule that a rejection selects" do
    source = <<~SPEC
      %keywords WORD "if"
      %%
      [a-z]+  [channel: :noise] reject!
      [a-z]+  emit :WORD
      [0-9]+  reject!
      [0-9]  [channel: :digits] emit :DIGIT
      "!"  [after_token: :WORD] emit :AFTER
      "!"  emit :BANG
      %%
      class RejectHookLexer < Flexr::Lexer
      end
    SPEC
    runner = <<~RUBY
      load ARGV.first
      print [RejectHookLexer.new("!ab!if12").tokens, RejectHookLexer.new("12").tokens(channels: :all)]
    RUBY
    Dir.mktmpdir do |directory|
      path = File.join(directory, "hooks.flexr")
      generated = File.join(directory, "hooks.generated.rb")
      standalone = File.join(directory, "hooks.standalone.rb")
      File.binwrite(path, source)
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate

      [runtime_file(path), generated, standalone].each do |file|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless file == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file)
        expect(status).to be_success, stderr
        expect(stdout).to eq([
          [[:BANG, "!"], [:WORD, "ab"], [:AFTER, "!"], [:IF, "if"]], [[:DIGIT, "1"], [:DIGIT, "2"]]
        ].to_s)
      end
    end
  end

  it "replays named captures for the selected candidate" do
    scanner = lexer do
      rule(/(?<all>a+)/) { reject! }
      rule(/(?<one>a)/) { emit :ONE, captures.fetch(:one) }
    end
    expect(scanner.new("aa").tokens).to eq([[:ONE, "a"], [:ONE, "a"]])
  end

  it "keeps streaming input on the same candidates" do
    scanner = lexer do
      rule(/a+/) { text.bytesize > 1 ? reject! : emit(:RUN) }
      rule("aa", emit: :PAIR)
      rule(/[ \n]/, skip: true)
    end
    input = "aaa aa a\naaaa"
    expected = scanner.new(input).tokens
    expect(expected).to eq([[:PAIR, "aa"], [:RUN, "a"], [:PAIR, "aa"], [:RUN, "a"], [:PAIR, "aa"], [:PAIR, "aa"]])
    expect(scanner.new(StringIO.new(input), retain_input: false, chunk_size: 1).tokens).to eq(expected)
    push = scanner.push
    expect(input.each_char.flat_map { |char| push.feed(char) } + push.finish).to eq(expected)
  end

  it "rejects firstmatch lexers and actions outside a rule match" do
    expect do
      lexer do
        backend :firstmatch
        rule(/a/) { reject! }
      end.compile!
    end.to raise_error(Flexr::CompileError) { |error| expect(error.diagnostic.code).to eq("FLEXR-E013") }

    eof = lexer do
      rule(/a/, emit: :A)
      on_eof { reject! }
    end
    expect { eof.new("a").tokens }.to raise_error(Flexr::Runtime::RejectError, /rule action/)
  end

  it "reports reject! in a shortest-match state" do
    scanner = lexer do
      rule("<") { begin_state :body }
      state(:body, match: :shortest) { rule(/a+/) { reject! } }
    end
    expect { scanner.new("<aa").tokens }.to raise_error(Flexr::Runtime::RejectError, /match: :shortest/) { |error|
      expect(error.byte_pos).to eq(1)
    }
  end

  it "requires option :reject when no action names reject!" do
    helper = lexer do
      define_method(:retry_shorter) { reject! }
      rule(/aa/) { retry_shorter }
      rule("a", emit: :A)
    end
    expect { helper.new("aa").tokens }.to raise_error(Flexr::CompileError) { |error|
      expect(error.diagnostic.code).to eq("FLEXR-E013")
      expect(error.diagnostic.help).to include("option :reject")
    }

    enabled = lexer do
      option :reject
      define_method(:retry_shorter) { reject! }
      rule(/aa/) { retry_shorter }
      rule("a", emit: :A)
    end
    expect(enabled.new("aa").tokens).to eq([[:A, "a"], [:A, "a"]])
  end

  it "leaves lexers without reject! on their existing scan paths" do
    plain = lexer do
      rule(/a+/) { emit :RUN }
      rule("a", emit: :A)
    end
    plain.compile!
    expect(plain.ancestors).not_to include(Flexr::Runtime::Reject)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "plain.flexr")
      File.binwrite(path, "%%\na+  emit :RUN\n%%\nclass PlainRun < Flexr::Lexer\nend\n")
      expect(Flexr::Generator.new(path).generate).not_to include("Reject")
      expect(Flexr::Generator.new(path, options: { standalone: true }).generate).not_to include("module Reject")
    end
  end

  it "rejects firstmatch specifications during static generation" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "firstmatch.flexr")
      File.binwrite(path, "%backend firstmatch\n%%\na+  reject!\n%%\nclass FirstRun < Flexr::Lexer\nend\n")
      expect { Flexr::Generator.new(path).generate }.to raise_error(Flexr::CompileError) { |error|
        expect(error.diagnostic.code).to eq("FLEXR-E013")
      }
    end
  end

  it "keeps runtime, generated and standalone lexers identical" do
    source = <<~'SPEC'
      %token_kind struct
      %%
      a+  text.bytesize > 2 ? reject! : emit(:RUN)
      "aa"  [priority: 1] emit :PAIR
      "a"  emit :SINGLE
      [b-z][a-z]*  text.end_with?("z") ? reject! : emit(:WORD)
      [ \n]+  skip
      %%
      class RejectingLexer < Flexr::Lexer
      end
    SPEC
    runner = <<~'RUBY'
      require "json"
      require "stringio"
      load ARGV.first
      input = "aaa ab abz aaaa\nbaz"
      plain = RejectingLexer.new(input, error_mode: :token).tokens.map { |token| [token.type, token.value, token.location.byte_begin] }
      streamed = RejectingLexer.new(StringIO.new(input), error_mode: :token, retain_input: false, chunk_size: 1).tokens
        .map { |token| [token.type, token.value, token.location.byte_begin] }
      puts JSON.generate([plain, streamed])
    RUBY
    Dir.mktmpdir do |directory|
      path = File.join(directory, "reject.flexr")
      generated = File.join(directory, "reject.generated.rb")
      direct = File.join(directory, "reject.direct.rb")
      standalone = File.join(directory, "reject.standalone.rb")
      File.binwrite(path, source)
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: direct, options: { backend: :direct }).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate

      outcomes = [runtime_file(path), generated, direct, standalone].map do |file|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless file == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file)
        expect(status).to be_success, stderr
        JSON.parse(stdout)
      end
      expect(outcomes.uniq.length).to eq(1)
      plain, streamed = outcomes.first
      expect(streamed).to eq(plain)
      expect(plain).to eq([
        ["PAIR", "aa", 0], ["RUN", "a", 2], ["RUN", "a", 4], ["WORD", "b", 5], ["RUN", "a", 7], ["WORD", "b", 8],
        ["error", "z", 9], ["PAIR", "aa", 11], ["PAIR", "aa", 13], ["WORD", "ba", 16], ["error", "z", 18]
      ])
    end
  end

  describe "candidate limit" do
    let(:scanner) do
      lexer do
        rule(/a+/) { reject! }
        rule("a", emit: :A)
      end
    end

    it "loads the candidate-limit error only when it is needed" do
      script = <<~RUBY
        require "flexr"
        runtime = Flexr::Runtime
        abort "candidate-limit error was loaded eagerly" unless runtime.autoload?(:RejectLimitError)
        lexer = Class.new(Flexr::Lexer) { rule(/a+/) { reject! } }
        begin
          lexer.new("aa", max_reject_candidates: 0).tokens
          abort "no candidate-limit error"
        rescue runtime::RejectLimitError => error
          abort "wrong resource error" unless error.is_a?(runtime::ResourceLimitError) && error.code == "FLEXR-E013"
        end
        abort "autoload did not resolve" if runtime.autoload?(:RejectLimitError)
      RUBY
      lib = File.expand_path("../lib", __dir__)
      _, stderr, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
      expect(status).to be_success, stderr
    end

    it "raises RejectLimitError before recording a candidate beyond max_reject_candidates" do
      expect(scanner.new("aaaa", max_reject_candidates: 5).tokens).to eq([[:A, "a"]] * 4)

      recorded = 0
      allow(Flexr::Runtime::Reject::Candidate).to receive(:new).and_wrap_original do |original, **fields|
        recorded += 1
        original.call(**fields)
      end
      expect { scanner.new("aaaa", max_reject_candidates: 4).tokens }.to raise_error(Flexr::Runtime::RejectLimitError) { |error|
        expect(error).to be_a(Flexr::Runtime::ResourceLimitError)
        expect(error.code).to eq("FLEXR-E013")
        expect(error.byte_pos).to eq(0)
        expect(error.message).to include("max_reject_candidates (4)")
        expect(error.diagnostic.help).to include("max_reject_candidates")
      }
      expect(recorded).to eq(4)
    end

    it "uses the documented default, accepts the option on the first instance and push lexers, and validates it" do
      expect(Flexr::Runtime::Reject::DEFAULT_MAX_CANDIDATES).to eq(4096)
      expect(scanner.new("a").max_reject_candidates).to eq(4096)
      expect(scanner.new("a" * 4095).tokens.length).to eq(4095)
      expect { scanner.new("a" * 4095, max_reject_candidates: 4095).tokens }.to raise_error(Flexr::Runtime::RejectLimitError)
      expect { scanner.new("a", max_reject_candidates: -1) }.to raise_error(ArgumentError, /max_reject_candidates/)

      push = scanner.push(max_reject_candidates: 2)
      expect { push.feed("aa") + push.finish }.to raise_error(Flexr::Runtime::RejectLimitError)

      quiet = lexer do
        rule(/a+/) { text.bytesize > 9 ? reject! : emit(:RUN) }
      end
      expect(quiet.new("aaa", max_reject_candidates: 0).tokens).to eq([[:RUN, "aaa"]])
    end
  end

  describe "reject-capable states" do
    it "wraps actions and records candidates only in states whose rules call reject!" do
      scanner = lexer do
        define_method(:helper_reject) { reject! }
        rule(/x+/) { helper_reject }
        rule("[") do
          push :inner
          emit :LBRACKET
        end
        state(:inner) do
          rule(/b+/) { text.bytesize > 1 ? reject! : emit(:B) }
          rule("]") do
            pop
            emit :RBRACKET
          end
        end
      end
      expect(scanner.new("[bb]").tokens).to eq([[:LBRACKET, "["], [:B, "b"], [:B, "b"], [:RBRACKET, "]"]])
      expect(scanner.__flexr_config.options[:reject_states]).to eq([:inner])
      expect { scanner.new("x").tokens }.to raise_error(Flexr::CompileError) { |error|
        expect(error.diagnostic.code).to eq("FLEXR-E013")
        expect(error.message).to include("state :initial")
        expect(error.diagnostic.help).to include("option :reject")
      }
    end

    it "includes inclusive states for rules declared at the top level and every state for option :reject" do
      inclusive = lexer do
        rule(/a+/) { text.bytesize > 1 ? reject! : emit(:A) }
        state(:loose, inclusive: true) { rule("z", emit: :Z) }
        state(:strict) { rule("z", emit: :Z) }
      end
      inclusive.compile!
      expect(inclusive.__flexr_config.options[:reject_states]).to eq(%i[initial loose])

      helper = lexer do
        option :reject
        define_method(:helper_reject) { reject! }
        rule(/a+/) { text.bytesize > 1 ? helper_reject : emit(:A) }
        state(:strict) { rule(/b+/) { text.bytesize > 1 ? helper_reject : emit(:B) } }
        rule("<") do
          begin_state :strict
          skip
        end
      end
      expect(helper.new("aa<bb").tokens).to eq([[:A, "a"], [:A, "a"], [:B, "b"], [:B, "b"]])
      expect(helper.__flexr_config.options[:reject_states]).to be_nil
    end

    it "records the states in generated artifacts" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "states.flexr")
        File.binwrite(path, <<~SPEC)
          %x inner
          %s loose
          %%
          "["  push :inner; emit :LBRACKET
          <inner>b+  text.bytesize > 1 ? reject! : emit(:B)
          <loose>"z"  emit :Z
          %%
          class RejectStates < Flexr::Lexer
          end
        SPEC
        expect(Flexr::Generator.new(path).generate).to include("reject_states: [:inner]")

        File.binwrite(path, <<~SPEC)
          %x inner
          %%
          a+  helper_reject
          <inner>b  emit :B
          %%
          class RejectStates < Flexr::Lexer
            def helper_reject = reject!
          end
        SPEC
        expect(Flexr::Generator.new(path).generate).to include("reject_states: [:initial, :inner]")
      end
    end
  end

  describe "effects" do
    def effect_lexer(effect, &)
      Class.new(Flexr::Lexer) do
        state(:other) { rule(/./, emit: :OTHER) }
        rule(/(?<pair>aa)/) do
          instance_exec(&effect)
          reject!
        end
        rule("a", emit: :A)
        rule("!", emit: :BANG)
        class_eval(&) if block_given?
      end
    end

    child = Class.new(Flexr::Lexer) { rule(/a/, emit: :CHILD) }
    {
      emit: proc { emit :A },
      echo: proc { echo },
      error!: proc { error!("bad") },
      push: proc { push :other },
      push_state: proc { push_state :other },
      pop: proc { pop },
      pop_state: proc { pop_state },
      begin_state: proc { begin_state :other },
      'state=': proc { self.state = :other },
      less: proc { less 1 },
      more: proc { more },
      push_input: proc { push_input "a" },
      delegate: proc { delegate child, capture: :pair },
      scan_until: proc { scan_until "!" },
      scan_until_line: proc { scan_until_line "!" }
    }.each do |name, effect|
      it "raises Flexr::RejectAfterEffectError when reject! follows #{name}" do
        expect { effect_lexer(effect).new("aa!", error_mode: :token).tokens }
          .to raise_error(Flexr::RejectAfterEffectError) { |error|
            expect(error).to be_a(Flexr::Runtime::RejectError)
            expect(error).to be_a(Flexr::LexError)
            expect(error.effect).to eq(name)
            expect(error.code).to eq("FLEXR-E013")
            expect(error.message).to eq("reject! after #{name}")
            expect(error.byte_pos).to eq(0)
          }
      end
    end

    it "treats reads and skip as free of effects" do
      reads = effect_lexer(proc { skip if text == "aa" && captures[:pair] == "aa" && lineno == 1 && byte_pos == 2 })
      expect(reads.new("aa").tokens).to eq([[:A, "a"], [:A, "a"]])
    end

    it "counts effects inside blocks the action yields to" do
      scanner = effect_lexer(proc { [1].each { push :other } })
      expect { scanner.new("aa").tokens }.to raise_error(Flexr::RejectAfterEffectError, "reject! after push")

      nested = lexer do
        rule(/aa/) { [1].each { reject! } }
        rule("a", emit: :A)
      end
      expect(nested.new("aa").tokens).to eq([[:A, "a"], [:A, "a"]])
    end

    it "stops at an effect that runs while reject! unwinds a method" do
      log = []
      scanner = lexer do
        define_method(:emit_after_yield) do |&block|
          block.call
        ensure
          emit :LEAK
          log << :leaked
        end
        rule(/aa/) { emit_after_yield { reject! } }
        rule("a", emit: :A)
      end
      expect { scanner.new("aa").tokens }.to raise_error(Flexr::RejectAfterEffectError) { |error|
        expect(error.effect).to eq(:emit)
        expect(error.message).to eq("emit after reject!")
      }
      expect(log).to be_empty
    end

    it "still stops the lexer when the action rescues the error" do
      log = []
      continued = lexer do
        rule(/aa/) do
          emit :A
          begin
            reject!
          rescue Flexr::RejectAfterEffectError
            log << :rescued
          end
          log << :returned
        end
        rule("a", emit: :A)
      end
      expect { continued.new("aa").next_token }.to raise_error(Flexr::RejectAfterEffectError, "reject! after emit")
      expect(log).to eq(%i[rescued returned])

      log.clear
      effect_after_rescue = lexer do
        define_method(:emit_after_yield) do |&block|
          block.call
        ensure
          emit :LEAK
        end
        rule(/aa/) do
          begin
            emit_after_yield { reject! }
          rescue StandardError
            log << :rescued
          end
          emit :LATE
          log << :late
        end
        rule("a", emit: :A)
      end
      expect { effect_after_rescue.new("aa").next_token }.to raise_error(Flexr::RejectAfterEffectError, "emit after reject!")
      expect(log).to eq([:rescued])
    end

    it "documents that Ruby-side changes made before reject! are kept" do
      appended = []
      scanner = lexer do
        rule(/aa/) do
          appended << text
          reject!
        end
        rule("a", emit: :A)
      end
      expect(scanner.new("aa").tokens).to eq([[:A, "a"], [:A, "a"]])
      expect(appended).to eq(["aa"])
    end
  end

  describe "ranking" do
    it "ranks trailing context by total length rather than body length" do
      scanner = lexer do
        rule("abb", followed_by: "b") { reject! }
        rule("a", followed_by: "bb", emit: :CONTEXT)
        rule("ab", emit: :AB)
        rule("b", emit: :B)
      end
      expect(scanner.new("abbb").tokens).to eq([[:CONTEXT, "a"], [:B, "b"], [:B, "b"], [:B, "b"]])
    end

    it "tries every match that Ruby finds from each start, in rank order" do
      rules = [
        [/[ab]*/, {}], [/x*$/, {}], [/^a+/, { priority: 1 }], [/b+$/, {}], [/a+/, { followed_by: /a*b/ }], [/(?:a|é)+/, {}],
        [/a|ab/, { followed_by: /\n/ }], [/\n|b\n/, {}], [/[^\n]/, { priority: 1 }], [/b\b/, {}], [/(?<=a)b/, {}]
      ]
      log = []
      scanner = lexer do
        option :allow_empty_match
        rules.each_with_index do |(pattern, options), index|
          rule(pattern, **options) do
            log << [byte_pos - text.bytesize, index, byte_pos]
            reject!
          end
        end
      end
      match = lambda do |pattern, input, from, to|
        /\G(?:#{pattern})(?=(?m:.{#{input.length - to}})\z)/.match?(input, from)
      end
      ranked = lambda do |input, from|
        rules.each_with_index.flat_map do |(pattern, options), index|
          (from..input.length).filter_map do |to|
            next unless match.call(pattern, input, from, to)

            context = options[:followed_by]
            total = context ? input.length.downto(to).find { |ending| match.call(context, input, to, ending) } : to
            next unless total

            start, body, whole = [from, to, total].map { |length| input[0, length].bytesize }
            [[-whole, -options.fetch(:priority, 0), index, -body], [start, index, body]]
          end
        end.sort.map(&:last)
      end

      (1..4).flat_map { |length| %W[a b \n é].repeated_permutation(length).map(&:join) }.each do |input|
        log.clear
        scanner.new(input, error_mode: :token).tokens
        expect(log).to eq((0...input.length).flat_map { |from| ranked.call(input, from) }), input.inspect
      end
    end

    it "gives captures only to the candidate that has them" do
      seen = []
      scanner = lexer do
        rule(/ab|\r\n/) { reject! }
        rule(/(?<all>cb)/) do
          seen << captures
          reject!
        end
        rule(/(?<first>[ac])/) do
          seen << captures
          emit :A
        end
        rule(/(?<break>\R)|(?<return>\r)/, followed_by: "\n") do
          seen << captures
          emit :BREAK
        end
        rule(/[b\n]/) do
          seen << captures
          emit :OTHER
        end
      end
      expect(scanner.new("abcb\r\n").tokens)
        .to eq([[:A, "a"], [:OTHER, "b"], [:A, "c"], [:OTHER, "b"], [:BREAK, "\r"], [:OTHER, "\n"]])
      expect(seen).to eq([{ first: "a" }, {}, { all: "cb" }, { first: "c" }, {}, { break: nil, return: "\r" }, {}])
    end

    it "tries longer bodies of the same rule first when their total lengths tie" do
      log = []
      scanner = lexer do
        rule(/a+/, followed_by: /a*b/) do
          log << text
          reject!
        end
        rule(/[ab]/, emit: :C)
      end
      expect(scanner.new("aaab").next_token).to eq([:C, "a"])
      expect(log).to eq(%w[aaa aa a])
    end
  end

  describe "parser expectations and previous-token filters" do
    let(:scanner) do
      lexer do
        rule(/[a-z]+/) { reject! }
        rule(/[a-z]/, emit: :FIRST, not_after_token: %i[FIRST NEXT])
        rule(/[a-z]/, emit: :NEXT, after_token: %i[FIRST NEXT])
      end
    end

    it "filters candidates by the previous token, including tokens a candidate emitted" do
      expect(scanner.new("abc").tokens).to eq([[:FIRST, "a"], [:NEXT, "b"], [:NEXT, "c"]])
    end

    it "intersects expect: with the previous-token filters" do
      expect(scanner.new("abc", error_mode: :token).next_token(expect: %i[NEXT])).to eq([:error, "a"])
      expect(scanner.new("abc").next_token(expect: %i[FIRST NEXT])).to eq([:FIRST, "a"])
    end

    it "applies parser_state: terminal sets to candidates in runtime and generated lexers" do
      source = <<~SPEC
        %%
        "/"[a-z]+"/"  reject!
        "/"  emit :DIV
        "/"  emit :SLASH
        [a-z]+  emit :IDENT
        %%
        class RejectParserLexer < Flexr::Lexer
        end
      SPEC
      runner = <<~RUBY
        require "json"
        load ARGV.first
        RejectParserLexer.compile!
        contexts = { terminal_sets: [%i[SLASH IDENT]], rule_masks: [[1, 0, 1, 1]], states: [0] }
        Flexr::Runtime::ParserContexts.install(RejectParserLexer, contexts)
        lexer = RejectParserLexer.new("/x/")
        puts JSON.generate([lexer.next_token(parser_state: 0), RejectParserLexer.new("/x/").next_token])
      RUBY
      Dir.mktmpdir do |directory|
        path = File.join(directory, "parser.flexr")
        generated = File.join(directory, "parser.generated.rb")
        File.binwrite(path, source)
        Flexr::Generator.new(path, output: generated, options: { backend: :direct }).generate
        outcomes = [runtime_file(path), generated].map do |file|
          stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", runner, file)
          expect(status).to be_success, stderr
          JSON.parse(stdout)
        end
        expect(outcomes).to all(eq([%w[SLASH /], %w[DIV /]]))
      end
    end
  end

  describe "streaming and configured limits" do
    let(:plain) do
      lexer do
        rule(/ab/, emit: :AB)
        rule(/abcdef/, emit: :LONG)
        rule(/[a-z]/, emit: :LETTER)
      end
    end
    let(:rejecting) do
      lexer do
        rule(/ab/) { reject! }
        rule(/abcdef/, emit: :LONG)
        rule(/[a-z]/, emit: :LETTER)
      end
    end

    it "replays only the rejected match and counts the replay against max_steps and cancellation" do
      baseline = plain.new("abcde", max_steps: 1_000)
      baseline.next_token
      replayed = rejecting.new("abcde", max_steps: 1_000)
      expect(replayed.next_token).to eq([:LETTER, "a"])
      expect(replayed.steps - baseline.steps).to eq(2)

      expect { rejecting.new("abcde", max_steps: baseline.steps + 1).next_token }
        .to raise_error(Flexr::Runtime::StepLimitError)
      calls = 0
      cancelled = rejecting.new("abcde", cancellation: -> { (calls += 1) > baseline.steps })
      expect { cancelled.next_token }.to raise_error(Flexr::Runtime::CancelledError)
    end

    it "keeps the retained streaming buffer within the limit the first match needed" do
      input = "abcde abcdef"
      size = (1..input.bytesize).find do |limit|
        plain.new(StringIO.new(input), retain_input: false, chunk_size: 1, max_buffer_size: limit, error_mode: :token).tokens
      rescue Flexr::Runtime::BufferTooLargeError
        false
      end
      expected = rejecting.new(input, error_mode: :token).tokens
      streamed = rejecting.new(StringIO.new(input), retain_input: false, chunk_size: 1, max_buffer_size: size,
                                                     error_mode: :token).tokens
      expect(streamed).to eq(expected)
      expect(expected.first(2)).to eq([[:LETTER, "a"], [:LETTER, "b"]])
      push = rejecting.push(max_buffer_size: size, error_mode: :token)
      expect(input.each_char.flat_map { |char| push.feed(char) } + push.finish).to eq(expected)
    end
  end

  describe "incremental and parallel scanning" do
    let(:scanner) do
      lexer do
        token_kind :struct
        rule(/[a-z]+/) { text.bytesize > 3 ? reject! : emit(:WORD) }
        rule(/[a-z]{1,2}/, emit: :SHORT)
        rule(/ +/, skip: true)
      end
    end

    it "rescans incremental documents in full even with pure_actions: true" do
      expect(Flexr::Runtime::RelexScanner).not_to receive(:new)
      input = "abcde fg"
      document = scanner.incremental(input, pure_actions: true)
      expect(document.tokens).to eq(scanner.new(input).tokens)
      updated = document.relex(Flexr::Runtime::Edit.new(start_byte: 6, end_byte: 8, replacement: "hijkl"))
      expect(updated.input).to eq("abcde hijkl")
      expect(updated.tokens).to eq(scanner.new(updated.input).tokens)
      expect(updated.tokens.map(&:value)).to eq(%w[abc de hij kl])
    end

    it "scans in parallel only through the serial path" do
      expect(Flexr::Runtime::ParallelPlan).not_to receive(:new)
      input = "abcde fg " * 100
      expect(scanner.parallel_tokens(input, workers: 2, min_bytes: 0)).to eq(scanner.new(input).tokens)
    end
  end

  it "reports states that can call reject! as inconclusive in flexr diff" do
    compare = lambda do |left, right|
      Dir.mktmpdir("flexr-diff-") do |directory|
        paths = [left, right].each_with_index.map do |body, index|
          path = File.join(directory, "#{index}.flexr")
          helper = body.include?("helper_reject") ? "def helper_reject = reject!" : ""
          File.write(path, "%x plain\n%%\n#{body}\n%%\nraise 'the specification must not execute'\nclass DiffLexer < Flexr::Lexer\n#{helper}\nend\n")
          path
        end
        out = StringIO.new
        status = Flexr::CLI.run(["diff", *paths, "--format", "json"], out: out, err: StringIO.new)
        [status, JSON.parse(out.string, symbolize_names: true).fetch(:states)]
      end
    end
    tail = <<~SPEC
      a  emit :A
      b  emit :B
      <plain>a  emit :A
    SPEC
    status, states = compare.call("ab  reject!\n#{tail}", tail)
    expect(status).to eq(2)
    expect(states).to eq([
      { state: "initial", status: "inconclusive", reason: "a rule in this state can call reject!" },
      { state: "plain", status: "equal" }
    ])

    status, states = compare.call("ab  helper_reject\n#{tail}", tail)
    expect(status).to eq(2)
    expect(states.map { |state| state[:reason] }).to all(eq("a rule in this state can call reject!"))
  end

  it "collects tokens of rules that cannot reject in the generated loop" do
    generate = lambda do |name, body = ""|
      Dir.mktmpdir do |directory|
        path = File.join(directory, "lexer.flexr")
        rules = "ab+  text.size > 3 ? reject! : emit(:AB)\n[a-z]+  emit :WORD\n[ ]+  skip"
        File.write(path, "%option reject\n%%\n#{rules}\n%%\nclass #{name} < Flexr::Lexer\n#{body}\nend\n")
        scope = Module.new
        scope.module_eval(Flexr::Generator.new(path).generate, path)
        scope.const_get(name)
      end
    end

    input = "xy abb abbb " * 40
    expected = [[:WORD, "xy"], [:AB, "abb"], [:WORD, "abbb"]] * 40
    plain = generate.call("RejectBatch")
    expect(plain.new(input).tokens).to eq(expected)
    expect(plain.new(input).send(:__flexr_generated_token_batch)).to eq(expected)

    # An override can reject from any rule, so its lexer takes every token through the rejecting scan.
    override = "def emit(type, value = text) = value == \"xy\" ? reject! : super"
    overriding = generate.call("RejectOverride", override)
    expect(overriding.new(input).send(:__flexr_generated_token_batch)).to be_nil
    expect(overriding.new("xy abb").tokens).to eq([[:WORD, "x"], [:WORD, "y"], [:AB, "abb"]])
  end

  it "gives generated and standalone lexers the normal API" do
    source = <<~SPEC
      %x inner
      %%
      a+  text.bytesize > 1 ? reject! : emit(:A)
      "!!"  emit :BANG; reject!
      "!"  emit :ONE
      "<"  push :inner; emit :OPEN
      <inner>">"  pop; emit :CLOSE
      <inner>[a-z]  emit :INNER
      %%
      class RejectApiLexer < Flexr::Lexer
      end
    SPEC
    runner = <<~RUBY
      require "json"
      load ARGV.first
      lexer = RejectApiLexer
      result = { tokens: lexer.new("aa<ab>a").tokens }
      begin
        lexer.new("aaaa", max_reject_candidates: 2).tokens
      rescue Flexr::Runtime::RejectLimitError => e
        result[:limit] = [e.code, e.class.ancestors.include?(Flexr::Runtime::ResourceLimitError)]
      end
      begin
        lexer.new("!!").tokens
      rescue Flexr::RejectAfterEffectError => e
        result[:effect] = [e.effect, e.code, e.message]
      end
      push = lexer.push(max_reject_candidates: 8)
      result[:push] = push.feed("aa") + push.finish
      result[:incremental] = lexer.incremental("aaa", pure_actions: true).tokens
      result[:parallel] = lexer.parallel_tokens("aa" * 10, workers: 2, min_bytes: 0)
      result[:states] = lexer.__flexr_config.options[:reject_states]
      result[:default] = lexer.new("").max_reject_candidates
      puts JSON.generate(result)
    RUBY
    Dir.mktmpdir do |directory|
      path = File.join(directory, "api.flexr")
      generated = File.join(directory, "api.generated.rb")
      standalone = File.join(directory, "api.standalone.rb")
      File.binwrite(path, source)
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate

      outcomes = [runtime_file(path), generated, standalone].map do |file|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless file == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file)
        expect(status).to be_success, stderr
        JSON.parse(stdout, symbolize_names: true)
      end
      expect(outcomes.uniq.length).to eq(1)
      expect(outcomes.first).to eq(
        tokens: [%w[A a], %w[A a], %w[OPEN <], %w[INNER a], %w[INNER b], %w[CLOSE >], %w[A a]],
        limit: ["FLEXR-E013", true], effect: ["emit", "FLEXR-E013", "reject! after emit"],
        push: [%w[A a], %w[A a]], incremental: [%w[A a], %w[A a], %w[A a]], parallel: [%w[A a]] * 20,
        states: ["initial"], default: 4096
      )
    end
  end
end
