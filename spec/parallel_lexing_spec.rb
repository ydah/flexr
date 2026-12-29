# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe "parallel lexing" do
  parallel_ruby = RUBY_ENGINE == "ruby" && Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("4.0.6")

  before(:example, :requires_ractors) do
    skip "requires CRuby 4.0.6 or newer" unless parallel_ruby
  end

  # A lookbehind keeps a runtime lexer out of the serial token loop, so workers scan and the coordinator joins.
  joined_rule = proc { rule(/(?<=@)#/, emit: :TAGGED) }

  def count_coordinator_scans(&)
    count = 0
    trace = TracePoint.new(:call) do |event|
      count += 1 if event.method_id == :next_token && event.self.is_a?(Flexr::Lexer)
    end
    tokens = trace.enable(target_thread: Thread.current, &)
    [tokens, count]
  end

  it "returns the serial token stream from multiple real Ractors", :requires_ractors do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule("\n", emit: :NEWLINE)
      rule(/ +/, skip: true)
      instance_exec(&joined_rule)
    end
    input = "alpha beta\n" * 12
    expected = lexer.new(input).tokens

    expect(Ractor).to receive(:new).at_least(:twice).and_call_original
    actual, coordinator_scans = count_coordinator_scans { lexer.parallel_tokens(input, workers: 3, min_bytes: 0) }

    expect(actual).to eq(expected)
    expect(coordinator_scans).to be < expected.length
  end

  it "relexes only the mismatched section of a structured UTF-8 token stream", :requires_ractors do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/éééé/, emit: :QUAD)
      rule("é", emit: :SINGLE)
      rule("!", emit: :MARK)
      rule("\n", emit: :NEWLINE)
      instance_exec(&joined_rule)
    end
    input = "#{'é' * 2350}!\n#{'éééé!' * 811}!!!!!"
    expected = lexer.new(input, filename: "blocks.txt").tokens

    expect(Ractor).to receive(:new).at_least(:twice).and_call_original
    actual, coordinator_scans = count_coordinator_scans do
      lexer.parallel_tokens(input, workers: 3, min_bytes: 0, filename: "blocks.txt")
    end

    expect(actual).to eq(expected)
    expect(coordinator_scans).to be_between(1, expected.length - 1)
  end

  it "uses a serial scan below the input threshold" do
    lexer = Class.new(Flexr::Lexer) { rule(/[a-z]+/, emit: :WORD) }

    expect(Ractor).not_to receive(:new)
    expect(lexer.parallel_tokens("word")).to eq([[:WORD, "word"]])
  end

  it "rejects arguments that it cannot use" do
    lexer = Class.new(Flexr::Lexer) { rule(/[a-z]+/, emit: :WORD) }

    [nil, :word, StringIO.new("word")].each do |input|
      expect { lexer.parallel_tokens(input) }.to raise_error(ArgumentError, "parallel input must be a String")
    end
    [0, -1, 2.0, nil].each do |workers|
      expect { lexer.parallel_tokens("word", workers: workers) }
        .to raise_error(ArgumentError, "workers must be a positive Integer")
    end
    [-1, 0.0, nil].each do |min_bytes|
      expect { lexer.parallel_tokens("word", min_bytes: min_bytes) }
        .to raise_error(ArgumentError, "min_bytes must be a nonnegative Integer")
    end
  end

  { "4.0.10" => false, "4.1.0" => true }.each do |version, parallel|
    it "#{parallel ? 'starts Ractors' : 'uses the serial path'} on Windows CRuby #{version} while another thread is alive" do
      stub_const("RUBY_VERSION", version)
      stub_const("RUBY_PLATFORM", "x64-mingw-ucrt")
      lexer = Class.new(Flexr::Lexer) do
        rule(/./, emit: :LETTER)
        instance_exec(&joined_rule)
      end
      input = "word" * 12
      expected = lexer.new(input).tokens
      thread = Thread.new { sleep }
      # Raises instead of running, because a real Ractor can hang here.
      allow(Ractor).to receive(:new).and_raise("started a Ractor")

      scan = -> { lexer.parallel_tokens(input, workers: 3, min_bytes: 0) }
      parallel ? expect(&scan).to(raise_error("started a Ractor")) : expect(scan.call).to(eq(expected))
    ensure
      thread&.kill&.join
    end
  end

  ["3.4.13", "4.0.5"].each do |version|
    it "uses the serial path on CRuby #{version}" do
      stub_const("RUBY_VERSION", version)
      lexer = Class.new(Flexr::Lexer) { rule(/./, emit: :LETTER) }
      input = "word" * 12

      expect(Ractor).not_to receive(:new)
      expect(lexer.parallel_tokens(input, workers: 3, min_bytes: 0)).to eq(lexer.new(input).tokens)
    end
  end

  it "executes opaque actions once without starting Ractors" do
    calls = []
    lexer = Class.new(Flexr::Lexer) do
      rule(/./) do
        calls << text
        emit(:CHARACTER, calls.length)
      end
    end

    expect(Ractor).not_to receive(:new)
    expect(lexer.parallel_tokens("abcdef", workers: 3, min_bytes: 0)).to eq((1..6).map { |n| [:CHARACTER, n] })
    expect(calls).to eq(%w[a b c d e f])
  end

  it "runs a lexer with an EOF action serially and emits EOF once" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/./, emit: :CHARACTER)
      on_eof { emit(:END) }
    end

    expect(Ractor).not_to receive(:new)
    expect(lexer.parallel_tokens("abc", workers: 3, min_bytes: 0)).to eq([[:CHARACTER, "a"], [:CHARACTER, "b"],
                                                                        [:CHARACTER, "c"], [:END, ""]])
  end

  it "raises the serial lexical error with absolute source coordinates", :requires_ractors do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule("\n", skip: true)
      instance_exec(&joined_rule)
    end
    input = "#{"word\n" * 12}?"

    expect(Ractor).to receive(:new).at_least(:twice).and_call_original
    expect do
      lexer.parallel_tokens(input, workers: 3, min_bytes: 0, filename: "invalid.txt")
    end.to raise_error(Flexr::LexError) { |error|
      expect([error.byte_pos, error.line, error.filename]).to eq([60, 13, "invalid.txt"])
    }
  end

  it "keeps the serial path for runtime lexers whose serial scan collects tokens in one loop" do
    lexer = Class.new(Flexr::Lexer) { rule(/./, emit: :LETTER) }

    expect(Ractor).not_to receive(:new)
    expect(lexer.parallel_tokens("word" * 12, workers: 3, min_bytes: 0)).to eq(lexer.new("word" * 12).tokens)
  end

  { "text.to_i" => 3, "text.to_i + 0" => 0 }.each do |value, workers|
    it "starts #{workers} workers for an action that emits #{value}", :requires_ractors do
      Dir.mktmpdir("flexr-parallel-") do |directory|
        specification = File.join(directory, "values.flexr")
        File.write(specification, <<~FLEXR)
          %%
          [0-9]+  emit :INTEGER, #{value}
          [a-zé]+  emit(:NAME, text.upcase)
          \\n  skip
          %%
          class ParallelValuesLexer < Flexr::Lexer
          end
        FLEXR
        artifact = File.join(directory, "values.rb")
        File.write(artifact, Flexr::Generator.new(specification).generate)
        lexer = load_fixture(artifact)::ParallelValuesLexer

        expect(Ractor).to receive(:new).exactly(workers).times.and_call_original
        expect(lexer.parallel_tokens("é\n12\n" * 40, workers: 3, min_bytes: 0)).to eq([[:NAME, "É"], [:INTEGER, 12]] * 40)
      end
    end
  end

  it "scans generated lexers with other values in one batch, because their actions cannot move to a Ractor" do
    Dir.mktmpdir("flexr-parallel-expression-") do |directory|
      specification = File.join(directory, "expression.flexr")
      File.write(specification, <<~'FLEXR')
        %%
        [a-z]+  emit :NAME, text.to_sym
        [0-9]+  emit :INTEGER, text.to_i
        [ \n]+  skip
        %%
        class ParallelExpressionLexer < Flexr::Lexer
        end
      FLEXR
      [false, true].each do |standalone|
        artifact = File.join(directory, "expression_#{standalone}.rb")
        File.write(artifact, Flexr::Generator.new(specification, options: { standalone: standalone }).generate)
        script = 'load ARGV[0]; p ParallelExpressionLexer.parallel_tokens("ab 12\n" * 40, workers: 3, min_bytes: 0).uniq'
        output, error, status = Open3.capture3(RbConfig.ruby, *(standalone ? [] : %w[-Ilib -rflexr]), "-W0", "-e", script, artifact)

        expect(status).to be_success, error
        expect(output.chomp).to eq("[[:NAME, :ab], [:INTEGER, 12]]")
      end
    end
  end

  # Workers scan slices, or join scans of the whole input in lexers without a token batch.
  # A match that depends on text around it needs the whole input, and the serial loop is faster there.
  [[:table, false, :array, "", 3], [:table, true, :array, "", 3], [:table, false, :struct, "", 3], [:direct, true, :struct, "^é+  emit :LINE_START", 0],
   [:table, true, :struct, "", 3], [:direct, true, :struct, "é+  [after_token: :WORD] emit :AFTER_WORD", 0],
   [:table, false, :array, "^é+  emit :LINE_START", 0], [:table, false, :array, "é+$  emit :LINE_END", 0],
   [:table, false, :array, "é+(?=!)  emit :MARKED", 0], [:table, false, :array, "\\Aé+  emit :FIRST", 0]].each do |backend, standalone, kind, extra, workers|
    it "matches a full scan in generated #{backend} mode with standalone=#{standalone}, #{kind} tokens and #{extra.inspect}" do
      source = <<~FLEXR
        %token_kind #{kind}
        %%
        #{extra}
        é+  emit :WORD
        "!"  emit :MARK
        \\r?\\n  skip
        %%
        class ParallelParityLexer < Flexr::Lexer
        end
      FLEXR
      runner = <<~'RUBY'
        load ARGV.fetch(0)
        started = 0
        launch = Ractor.method(:new)
        Ractor.define_singleton_method(:new) do |*args, **kwargs, &block|
          started += 1
          launch.call(*args, **kwargs, &block)
        end
        scan = ->(input, **options) { ParallelParityLexer.parallel_tokens(input, workers: 3, min_bytes: 0, **options) }
        input = "éé!é\r\n" * 30 + "é!é"
        expected = ParallelParityLexer.new(input, filename: "lines.txt").tokens
        2.times { abort "parallel tokens differ" unless scan.call(input, filename: "lines.txt") == expected }
        expected_workers = Integer(ARGV.fetch(1)) * 2
        abort "expected #{expected_workers} Ractors, started #{started}" unless started == expected_workers

        broken = "éé!é\n" * 30 + "?" + "é\n" * 30
        errors = [-> { ParallelParityLexer.new(broken, filename: "bad.txt").tokens }, -> { scan.call(broken, filename: "bad.txt") }].map do |run|
          run.call && abort("missing lexical error")
        rescue Flexr::LexError => error
          [error.message, error.byte_pos, error.line, error.filename]
        end
        abort "errors differ: #{errors.inspect}" unless errors.uniq.size == 1
      RUBY

      Dir.mktmpdir("flexr-parallel-") do |directory|
        specification = File.join(directory, "parallel.flexr")
        artifact = File.join(directory, "parallel.rb")
        File.binwrite(specification, source)
        Flexr::Generator.new(specification, output: artifact, options: {backend: backend, standalone: standalone}).generate
        command = [RbConfig.ruby, *(standalone ? ["--disable-gems"] : %w[-Ilib -rflexr])]
        environment = standalone ? {"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil} : {}
        _output, error, status = Open3.capture3(environment, *command, "-e", runner, artifact, parallel_ruby ? workers.to_s : "0")

        expect(status).to be_success, error
      end
    end
  end
end
