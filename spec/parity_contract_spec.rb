# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "flexr/trace"

RSpec.describe "runtime and generated parity" do
  def repository_root
    File.expand_path("..", __dir__)
  end

  def outcomes_for(source, class_name, inputs, streaming: false)
    Dir.mktmpdir("flexr-parity-") do |directory|
      spec = File.join(directory, "lexer.flexr")
      generated = File.join(directory, "lexer.generated.rb")
      standalone = File.join(directory, "lexer.standalone.rb")
      File.binwrite(spec, source)
      Flexr::Generator.new(spec, output: generated).generate
      Flexr::Generator.new(spec, output: standalone, options: { standalone: true }).generate

      {
        runtime: run_lexer_file(runtime_file(spec), class_name, inputs, load_path: true, streaming: streaming),
        generated: run_lexer_file(generated, class_name, inputs, load_path: true, streaming: streaming),
        standalone: run_lexer_file(standalone, class_name, inputs, load_path: false, streaming: streaming)
      }
    end
  end

  def runtime_file(spec)
    path = "#{spec}.rb"
    File.write(path, Flexr::Source.ruby_source(spec))
    path
  end

  def run_lexer_file(path, class_name, inputs, load_path:, streaming:)
    script = <<~RUBY
      require "json"
      require "stringio"
      load ARGV.fetch(0)
      lexer = Object.const_get(ARGV.fetch(1))
      inputs = JSON.parse(ARGV.fetch(2))
      tokens = inputs.map do |input|
        if #{streaming}
          lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false).tokens
        else
          lexer.new(input).tokens
        end
      end
      puts JSON.generate(tokens)
    RUBY
    command = [RbConfig.ruby]
    command.push("-I", File.join(repository_root, "lib")) if load_path
    command.push("-e", script, path, class_name, JSON.generate(inputs))
    stdout, stderr, status = Open3.capture3(*command)
    expect(status).to be_success, stderr
    JSON.parse(stdout)
  end

  def error_outcomes_for(source, class_name, input, options: {})
    Dir.mktmpdir("flexr-error-parity-") do |directory|
      spec = File.join(directory, "lexer.flexr")
      generated = File.join(directory, "lexer.generated.rb")
      standalone = File.join(directory, "lexer.standalone.rb")
      File.binwrite(spec, source)
      Flexr::Generator.new(spec, output: generated).generate
      Flexr::Generator.new(spec, output: standalone, options: { standalone: true }).generate

      {
        runtime: run_error_file(runtime_file(spec), class_name, input, options: options, load_path: true),
        generated: run_error_file(generated, class_name, input, options: options, load_path: true),
        standalone: run_error_file(standalone, class_name, input, options: options, load_path: false)
      }
    end
  end

  def run_error_file(path, class_name, input, options:, load_path:)
    script = <<~RUBY
      require "json"
      load ARGV.fetch(0)
      lexer = Object.const_get(ARGV.fetch(1))
      begin
        lexer.new(JSON.parse(ARGV.fetch(2)), filename: "input.txt", **JSON.parse(ARGV.fetch(3), symbolize_names: true)).tokens
        outcome = { kind: "tokens" }
      rescue => error
        continuation = error.continuation if error.respond_to?(:continuation)
        outcome = {
          kind: "error", class: error.class.name, message: error.message,
          code: error.respond_to?(:diagnostic) && error.diagnostic&.code,
          location: error.respond_to?(:diagnostic) && error.diagnostic&.location,
          note: error.respond_to?(:diagnostic) && error.diagnostic&.note,
          rule: error.respond_to?(:rule) && error.rule,
          filename: error.respond_to?(:filename) && error.filename,
          byte_pos: error.respond_to?(:byte_pos) && error.byte_pos,
          line: error.respond_to?(:line) && error.line,
          text: error.respond_to?(:text) && error.text,
          continuation: continuation && [continuation.byte_pos, continuation.expected_bytes.map { |range| [range.begin, range.end] },
                                         continuation.suffix&.bytes, continuation.eof]
        }
      end
      puts JSON.generate(outcome)
    RUBY
    command = [RbConfig.ruby]
    command.push("-I", File.join(repository_root, "lib")) if load_path
    command.push("-e", script, path, class_name, JSON.generate(input), JSON.generate(options))
    stdout, stderr, status = Open3.capture3(*command)
    expect(status).to be_success, stderr
    JSON.parse(stdout)
  end

  it "preserves runtime guard input locations in generated and standalone scanners" do
    source = <<~'RUBY'
      %%
      é|\n  skip
      a  less(0)
      %%
      class GuardLocationParityLexer < Flexr::Lexer
      end
    RUBY

    outcomes = error_outcomes_for(source, "GuardLocationParityLexer", "é\néa")

    expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
    expect(outcomes[:runtime]).to include("code" => "FLEXR-E021", "byte_pos" => 5, "location" => [5, 5],
                                          "note" => "rule /a/", "rule" => 1)
  end

  %i[table direct].each do |backend|
    it "reports the same incomplete-token continuation for #{backend} in all execution modes" do
      source = <<~RUBY
        %backend #{backend}
        %%
        ab[cd]  emit :WORD
        %%
        class ContinuationParityLexer < Flexr::Lexer
        end
      RUBY

      outcomes = error_outcomes_for(source, "ContinuationParityLexer", "ab")
      expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
      expect(outcomes[:runtime]).to include(
        "byte_pos" => 0, "location" => [2, 2], "continuation" => [2, [[0x63, 0x64]], [0x63], true]
      )
    end
  end

  it "scans octal byte escapes in runtime, generated, and standalone lexers" do
    source = <<~'RUBY'
      %%
      [\011\015]+  skip
      \303\xA9+  emit :LETTER, text.bytes
      \08|\1234  emit :ESCAPE
      %%
      class OctalParityLexer < Flexr::Lexer
      end
    RUBY
    input = "\x008\téé\rS4"
    expected = [[["ESCAPE", "\x008"], ["LETTER", "éé".bytes], ["ESCAPE", "S4"]]]
    expect(outcomes_for(source, "OctalParityLexer", [input], streaming: true).values).to all(eq(expected))
  end


  %i[table direct].each do |backend|
    it "preserves zero-width positive and negative lookahead in streamed #{backend} mode" do
      source = <<~'RUBY'.sub("BACKEND", backend.to_s)
        %backend BACKEND
        %%
        a(?=bc)b  emit :PREFIX
        -(?!\d)  emit :MINUS
        -\d+  emit :SIGNED
        .  emit :OTHER
        %%
        class LookaheadParityLexer < Flexr::Lexer
        end
      RUBY
      expected = [[["PREFIX", "ab"], ["OTHER", "c"], ["SIGNED", "-3"], ["MINUS", "-"]]]
      expect(outcomes_for(source, "LookaheadParityLexer", ["abc-3-"], streaming: true).values).to all(eq(expected))
    end
  end


  %i[table direct firstmatch].each do |backend|
    it "keeps ordered captures with streamed lookahead in #{backend} mode" do
      source = <<~RUBY.sub("BACKEND", backend.to_s)
        %backend BACKEND
        %%
        a(?!bc)  emit :NEGATIVE
        (?<left>a)(?=(?<tail>bc))|(?<right>a)  emit :POSITIVE, [captures[:left], captures[:tail], captures[:right]]
        .  emit :OTHER
        %%
        class LookaheadCaptureParityLexer < Flexr::Lexer
        end
      RUBY
      expected = [
        [["POSITIVE", ["a", "bc", nil]], %w[OTHER b], %w[OTHER c]],
        [%w[NEGATIVE a], %w[OTHER b], %w[OTHER d]]
      ]
      expect(outcomes_for(source, "LookaheadCaptureParityLexer", %w[abc abd], streaming: true).values).to all(eq(expected))
    end

    it "keeps source and line end assertions across chunks in #{backend} mode" do
      source = <<~'RUBY'.sub("BACKEND", backend.to_s)
        %backend BACKEND
        %%
        (?<strict>a\z)|(?<soft>a\Z)|(?<body>a)  emit :A, [captures[:strict], captures[:soft], captures[:body]]
        b$\nc  emit :MULTILINE
        (?m:.)  emit :OTHER
        %%
        class RightAnchorParityLexer < Flexr::Lexer
        end
      RUBY
      inputs = %W[a a\n a\nx b\nc]
      expected = [
        [["A", ["a", nil, nil]]],
        [["A", [nil, "a", nil]], %W[OTHER \n]],
        [["A", [nil, nil, "a"]], %W[OTHER \n], %w[OTHER x]],
        [%W[MULTILINE b\nc]]
      ]
      expect(outcomes_for(source, "RightAnchorParityLexer", inputs, streaming: true).values).to all(eq(expected))
    end
  end

  it "uses the following LF when replaying captures from a CR token" do
    source = <<~'RUBY'
      %%
      (?<atomic>\R)|(?<literal>\r)/\n  emit :BREAK, [captures[:atomic], captures[:literal]]
      \n  skip
      %%
      class LinebreakCaptureLexer < Flexr::Lexer
      end
    RUBY
    expected = [[["BREAK", [nil, "\r"]]]]
    expect(outcomes_for(source, "LinebreakCaptureLexer", ["\r\n"], streaming: true).values).to all(eq(expected))
  end

  %i[table direct].each do |backend|
    it "keeps CRLF atomic in streamed #{backend} scanners" do
      source = <<~'RUBY'.sub("BACKEND", backend.to_s)
        %backend BACKEND
        %%
        \R\n  emit :PAIR
        [\r\n]  emit :BYTE
        %%
        class LinebreakParityLexer < Flexr::Lexer
        end
      RUBY
      expected = [[["BYTE", "\r"], ["BYTE", "\n"], ["PAIR", "\r\n\n"]]]
      expect(outcomes_for(source, "LinebreakParityLexer", ["\r\n\r\n\n"], streaming: true).values).to all(eq(expected))
    end
  end

  %i[table direct auto].each do |backend|
    it "ends absence comments at the first close in every #{backend} scanner" do
      source = <<~'RUBY'.sub("BACKEND", backend.to_s)
        %backend BACKEND
        %accel strscan
        %%
        \/\*(?~\*\/)\*\/  emit :COMMENT
        (?m:.)  emit :OTHER
        %%
        class AbsenceParityLexer < Flexr::Lexer
        end
      RUBY
      input = "/*é\n***/x/**/"
      expected = [[["COMMENT", "/*é\n***/"], ["OTHER", "x"], ["COMMENT", "/**/"]]]
      expect(outcomes_for(source, "AbsenceParityLexer", [input]).values).to all(eq(expected))
    end

    it "uses explicit priority only for equal-length matches in #{backend}" do
      source = <<~RUBY
        %backend #{backend}
        %%
        [a-z]+  emit :IDENT
        "if"  [priority: 10] emit :IF
        "if"  [priority: 10] emit :LATER
        " "  skip
        %%
        class PriorityLexer < Flexr::Lexer
        end
      RUBY

      expected = [[%w[IF if], %w[IDENT ifx]]]
      expect(outcomes_for(source, "PriorityLexer", ["if ifx"]).values).to all(eq(expected))
    end
  end

  it "uses priority to break ties that include trailing lookahead" do
    source = <<~RUBY
      %%
      "ab"/"c"  emit :LOW
      "a"/"bc"  [priority: 10] emit :HIGH
      [abc]  emit :CHAR
      %%
      class TrailingPriorityLexer < Flexr::Lexer
      end
    RUBY

    expected = [[%w[HIGH a], %w[CHAR b], %w[CHAR c]]]
    expect(outcomes_for(source, "TrailingPriorityLexer", ["abc"]).values).to all(eq(expected))
  end

  it "explains priority in shadowing diagnostics and the input trace" do
    source = <<~RUBY
      %%
      "if"  [priority: -1] emit :LOW
      "if"  [priority: 10] emit :HIGH
      %%
      class PriorityDiagnosticLexer < Flexr::Lexer
      end
    RUBY
    parsed = Flexr::Source.read("test.flexr", source)
    diagnostics = Flexr::CLI.compile(parsed, overrides: { warn_level: :all }).diagnostics
    %w[FLEXR-W001 FLEXR-I001].each do |code|
      diagnostic = diagnostics.find { |item| item.code == code }
      expect(diagnostic.note).to include('"if"', "priority 10")
    end

    lexer = Class.new(Flexr::Lexer) do
      rule("if", emit: :LOW, priority: -1)
      rule("if", emit: :HIGH, priority: 10)
    end
    trace = Flexr::Trace.new(lexer.new("if"))
    expect(trace.run).to eq([[:HIGH, "if"]])
    expect(trace.steps.first).to include(reason: "priority")
    expect(trace.steps.first.fetch(:candidates)).to include(a_hash_including(rule: 1, priority: 10))
  end

  it "reports source order when several highest-priority matches tie" do
    lexer = Class.new(Flexr::Lexer) do
      rule("if", emit: :LOW)
      rule("if", emit: :HIGH, priority: 10)
      rule("if", emit: :LATER, priority: 10)
    end
    trace = Flexr::Trace.new(lexer.new("if"))
    expect(trace.run).to eq([[:HIGH, "if"]])
    expect(trace.steps.first.fetch(:reason)).to eq("rule_order")
  end

  it "rejects an artifact that requires unavailable runtime capabilities" do
    Dir.mktmpdir do |directory|
      source = File.join(directory, "lexer.flexr")
      generated = File.join(directory, "lexer.generated.rb")
      File.write(source, <<~RUBY)
        %%
        "if"  [channel: :comment, priority: 10] emit :IF
        (?<name>a\\z)  emit :END, captures[:name]
        %%
        class ABI2PriorityLexer < Flexr::Lexer
        end
      RUBY
      Flexr::Generator.new(source, output: generated).generate
      script = <<~RUBY
        require "flexr"
        case ARGV.fetch(1)
        when "explicit rule priority"
          Flexr::IR::Rule.send(:remove_method, :loses_priority_tie?)
        when "token channels"
          Flexr::Runtime.send(:remove_const, :Channels)
        when "regexp source-end assertions"
          Flexr::Runtime::ContextualRegexp.send(:undef_method, :invalid_eof)
        end
        begin
          load ARGV.fetch(0)
        rescue Flexr::CompileError => error
          puts error.diagnostic.code
          puts error.diagnostic.note
        end
      RUBY
      {
        "explicit rule priority" => "priority", "token channels" => "channels", "regexp source-end assertions" => "end_anchors"
      }.each do |feature, capability|
        output, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script, generated, feature)
        expect(status).to be_success, stderr
        expect(output).to include("FLEXR-E020", "missing capabilities: #{capability}\n")
      end
    end
  end

  it "uses the compiled absence language for trailing context in all modes" do
    source = <<~RUBY
      %backend firstmatch
      %%
      "x"/y(?~ab)ab  emit :X
      (?m:.)  emit :OTHER
      %%
      class AbsenceTrailingLexer < Flexr::Lexer
      end
    RUBY
    input = "xyab"
    expected = [[%w[X x], %w[OTHER y], %w[OTHER a], %w[OTHER b]]]
    expect(outcomes_for(source, "AbsenceTrailingLexer", [input]).values).to all(eq(expected))
  end

  it "expands named patterns with identical longest matches in all modes" do
    source = <<~RUBY
      IDENT [a-z]+
      KEYWORD "if"|"else"
      TERMINATED (?:[^a]|a+[^ab]|a+b[^a])*a+ba
      %%
      {KEYWORD}  emit :KEYWORD
      {IDENT}  emit :IDENT
      "<"{TERMINATED}  emit :SEGMENT
      "!"/{TERMINATED}  emit :LOOKAHEAD
      [ ]+  skip
      %%
      class AlgebraParityLexer < Flexr::Lexer
      end
    RUBY
    input = "if ify <éababa !aba"
    expected = [[%w[KEYWORD if], %w[IDENT ify], %w[SEGMENT <éaba], %w[IDENT ba], %w[LOOKAHEAD !], %w[IDENT aba]]]

    expect(outcomes_for(source, "AlgebraParityLexer", [input]).values).to all(eq(expected))
  end

  { "UTF_8" => "OTHER", "BINARY" => "BYTE" }.each do |encoding, byte_token|
    it "respects trailing absence anchors and boundaries in streaming #{encoding}" do
      source = <<~'RUBY'.sub("INPUT_ENCODING", encoding)
        %encoding INPUT_ENCODING
        %%
        "x"/^y(?~ab)ab  emit :ANCHOR
        "x\n"/^y(?~ab)ab  emit :ANCHOR
        "x"/y(?~ab)\xC3  emit :BYTE
        \xC3\xA9  skip
        (?m:.)  emit :OTHER
        %%
        class AbsenceTrailingBoundaryLexer < Flexr::Lexer
        end
      RUBY
      inputs = %W[xyab x\nyab xyé]
      expected = [
        [%w[OTHER x], %w[OTHER y], %w[OTHER a], %w[OTHER b]],
        [%W[ANCHOR x\n], %w[OTHER y], %w[OTHER a], %w[OTHER b]],
        [[byte_token, "x"], %w[OTHER y]]
      ]

      outcomes = outcomes_for(source, "AbsenceTrailingBoundaryLexer", inputs, streaming: true)
      expect(outcomes.values).to all(eq(expected))
    end
  end

  %i[table direct firstmatch].each do |backend|
    it "preserves trailing-context lookahead errors in every #{backend} mode" do
      source = <<~RUBY
        %backend #{backend}
        %%
        a/b+  skip
        %%
        class TrailingGuardParityLexer < Flexr::Lexer
        end
      RUBY

      outcomes = error_outcomes_for(source, "TrailingGuardParityLexer", "abbbb", options: { max_lookahead_size: 2 })

      expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
      expect(outcomes[:runtime]).to include("code" => "FLEXR-E024", "rule" => 0, "byte_pos" => 0,
                                            "note" => "rule /a/, followed_by: /b+/")
    end

    it "leaves trailing context for subsequent tokens in every #{backend} mode" do
      source = <<~RUBY
        %backend #{backend}
        %%
        a/b+  emit :A
        ab  emit :AB
        b+  emit :B
        .  emit :OTHER
        %%
        class TrailingMatchParityLexer < Flexr::Lexer
        end
      RUBY

      outcomes = outcomes_for(source, "TrailingMatchParityLexer", %w[abbbb ab a ac])

      expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
      expect(outcomes[:runtime]).to eq([
        [%w[A a], %w[B bbbb]], [%w[A a], %w[B b]], [%w[OTHER a]], [%w[OTHER a], %w[OTHER c]]
      ])
    end

    it "preserves token limit patterns and rule indices in every #{backend} mode" do
      source = <<~RUBY
        %backend #{backend}
        %%
        (?i:a+)  skip
        %%
        class GuardPatternParityLexer < Flexr::Lexer
        end
      RUBY

      outcomes = error_outcomes_for(source, "GuardPatternParityLexer", "AAaa", options: { max_token_size: 2 })

      expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
      expect(outcomes[:runtime]).to include("code" => "FLEXR-E012", "rule" => 0, "note" => "rule /(?i:a+)/ at byte 0")
    end
  end

  { "push :missing" => "FLEXR-E003", "public_send(:reject)" => "FLEXR-E013" }.each do |action, code|
    it "preserves #{code} input context and exception class in every mode" do
      source = <<~RUBY
        %%
        é|\\n  skip
        a  #{action}
        %%
        class ActionLocationParityLexer < Flexr::Lexer
        end
      RUBY

      outcomes = error_outcomes_for(source, "ActionLocationParityLexer", "é\néa")

      expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
      expect(outcomes[:runtime]).to include("class" => "Flexr::CompileError", "code" => code,
                                            "filename" => "input.txt", "byte_pos" => 6, "location" => [6, 6])
    end
  end

  it "preserves skip, emit and explicit nil tokens" do
    source = <<~RUBY
      %%
      a  skip
      b  emit :OPTION
      c  emit :BLOCK
      d  emit :BLOCK
      e  emit :OPTION
      f  emit(nil, text)
      %%
      class ActionPrecedenceParityLexer < Flexr::Lexer
      end
    RUBY

    outcomes = outcomes_for(source, "ActionPrecedenceParityLexer", ["abcdef"])
    expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
    expect(outcomes[:runtime]).to eq([[%w[OPTION b], %w[BLOCK c], %w[BLOCK d],
                                      %w[OPTION e], [nil, "f"]]])
  end

  it "preserves state membership and state-specific values" do
    source = <<~RUBY
      %x outer second
      %%
      1  begin_state :outer; skip
      2  begin_state :second; skip
      <outer>a  emit :NESTED, :OUTER
      <outer>b  emit :OUTER, :OUTER
      <second>a  emit :SECOND, :SECOND
      %%
      class StateScopeParityLexer < Flexr::Lexer
      end
    RUBY

    outcomes = outcomes_for(source, "StateScopeParityLexer", %w[1ab 2a])
    expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
    expect(outcomes[:runtime]).to eq([
      [%w[NESTED OUTER], %w[OUTER OUTER]],
      [%w[SECOND SECOND]]
    ])
  end

  it "rejects every specification mutation after compilation" do
    lexer = Class.new(Flexr::Lexer) { rule(/a/) { emit :A } }
    compiled = lexer.compile!
    mutations = [
      -> { lexer.rule(/b/) },
      -> { lexer.state(:other) { nil } },
      -> { lexer.on_eof { nil } },
      -> { lexer.emits(:A) },
      -> { lexer.backend(:direct) },
      -> { lexer.token_kind(:struct) },
      -> { lexer.encoding(Encoding::BINARY) },
      -> { lexer.option(:unicode) },
      -> { lexer.accel(:none) }
    ]

    mutations.each { |mutation| expect(&mutation).to raise_error(Flexr::FrozenSpecificationError) }
    expect { lexer.__flexr_config.options[:unicode] = true }.to raise_error(FrozenError)
    dfa = compiled.machines.fetch(:initial).dfa
    expect(dfa).to be_frozen
    expect { dfa.transitions.first[0] = 1 }.to raise_error(FrozenError)
  end

  it "validates runtime configuration and conflicting state declarations immediately" do
    expect { Class.new(Flexr::Lexer).backend(:tabel) }.to raise_error(ArgumentError, /backend/)
    expect { Class.new(Flexr::Lexer).accel(:strsacn) }.to raise_error(ArgumentError, /accel/)
    expect { Class.new(Flexr::Lexer).option(:unicdoe) }.to raise_error(ArgumentError, /option/)
    lexer = Class.new(Flexr::Lexer)
    lexer.state(:word, inclusive: true) { nil }
    expect { lexer.state(:word, inclusive: false) { nil } }.to raise_error(ArgumentError, /already declared/)
  end

  it "does not let user constants shadow generated Regexp and StringScanner references" do
    source = <<~RUBY
      %%
      a+  emit :A
      %%
      class ConstantShadowParityLexer < Flexr::Lexer
        Regexp = Object.new
        StringScanner = Object.new
      end
    RUBY

    outcomes = outcomes_for(source, "ConstantShadowParityLexer", ["aaa"])
    expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
    expect(outcomes[:generated]).to eq([[%w[A aaa]]])
  end

  it "returns the same structured error outcome in every mode" do
    source = <<~RUBY
      %%
      a  emit :A
      %%
      class ErrorOutcomeParityLexer < Flexr::Lexer
      end
    RUBY

    outcomes = error_outcomes_for(source, "ErrorOutcomeParityLexer", "x")
    expect(outcomes.values.uniq.one?).to be(true), outcomes.inspect
    expect(outcomes[:runtime]).to include(
      "kind" => "error", "class" => "Flexr::LexError", "filename" => "input.txt",
      "byte_pos" => 0, "line" => 1, "text" => "x"
    )
  end
end
