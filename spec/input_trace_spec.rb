# frozen_string_literal: true

require "open3"
require "stringio"

RSpec.describe "input tracing" do
  def trace_class(backend = :table)
    Class.new(Flexr::Lexer) do
      backend backend
      rule(/if/, emit: :IF)
      rule(/[a-z]+/, emit: :IDENT)
      rule(/==/, emit: :EQ)
      rule(/=/, emit: :ASSIGN)
      rule(/ +/, skip: true)
    end
  end

  it "reports actual candidates, longest matches, ties, and skipped actions" do
    lexer = trace_class.new("if == total")
    trace = Flexr::Trace.new(lexer)

    expect(trace.run).to eq([[:IF, "if"], [:EQ, "=="], [:IDENT, "total"]])
    expect(trace.steps.map { |step| step.values_at(:byte_begin, :text, :action, :reason) })
      .to eq([[0, "if", "emit", "rule_order"], [2, " ", "skip", "only_match"],
              [3, "==", "emit", "longest"], [5, " ", "skip", "only_match"],
              [6, "total", "emit", "only_match"]])
    expect(trace.steps[0][:candidates].map { |candidate| candidate.values_at(:rule, :length, :total_length) })
      .to eq([[0, 2, 2], [1, 2, 2]])
    expect(trace.steps[2][:candidates].map { |candidate| candidate.values_at(:rule, :length) })
      .to eq([[2, 2], [3, 1]])
  end

  it "uses firstmatch priority and Ruby alternation rather than DFA longest matching" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a|ab/, emit: :FIRST)
      rule(/ab/, emit: :SECOND)
      rule(/b/, emit: :B)
    end
    trace = Flexr::Trace.new(lexer.new("ab"))
    expect(trace.run).to eq([[:FIRST, "a"], [:B, "b"]])
    expect(trace.steps[0][:reason]).to eq("first_match")
    expect(trace.steps[0][:candidates].map { |candidate| candidate.values_at(:rule, :length) })
      .to eq([[0, 1], [1, 2]])
    streamed = Flexr::Trace.new(lexer.new(StringIO.new("ab"), chunk_size: 1))
    streamed.run
    expect(streamed.steps).to eq(trace.steps)
  end

  it "renders states, line anchors, channels, errors, and the end of input" do
    firstmatch = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/^a/, emit: :BOL)
      rule(/a$/, emit: :EOL)
      rule(/\w+/, emit: :WORD, channel: :note)
      rule(/[ \n]/, skip: true)
      rule("(") { push :strict }
      rule("[") { push :mixed }
      state(:strict) { rule(/z/) { pop; emit :Z } } # rubocop:disable Style/Semicolon
      state(:mixed, inclusive: true) { rule(/!/) { pop } }
      on_eof { emit :EOF }
    end
    longest = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule(/if/, emit: :KEY, priority: 3)
      rule(/#.*/, emit: :COMMENT, channel: :comment)
      rule(/\n/, skip: true)
    end
    render = ->(lexer, input) { Flexr::Trace.new(lexer.new(input, error_mode: :token)).tap(&:run).render }

    expect(render.call(firstmatch, "a a\na(z[a!?")).to eq(<<~TRACE.chomp)
      @0 "a" state=initial candidates: rule 0(1/1) rule 2(1/1) -> rule 0 emit (first_match) state=initial [:BOL, "a"]
      @1 " " state=initial candidates: rule 3(1/1) -> rule 3 skip (first_match) state=initial
      @2 "a" state=initial candidates: rule 1(1/1) rule 2(1/1) -> rule 1 emit (first_match) state=initial [:EOL, "a"]
      @3 "\\n" state=initial candidates: rule 3(1/1) -> rule 3 skip (first_match) state=initial
      @4 "a" state=initial candidates: rule 0(1/1) rule 2(1/1) -> rule 0 emit (first_match) state=initial [:BOL, "a"]
      @5 "(" state=initial candidates: rule 4(1/1) -> rule 4 skip (first_match) state=strict
      @6 "z" state=strict candidates: rule 6(1/1) -> rule 6 emit (first_match) state=initial [:Z, "z"]
      @7 "[" state=initial candidates: rule 5(1/1) -> rule 5 skip (first_match) state=mixed
      @8 "a" state=mixed candidates: rule 2(1/1) -> rule 2 channel=:note emit (first_match) state=mixed [:WORD, "a"]
      @9 "!" state=mixed candidates: rule 7(1/1) -> rule 7 skip (first_match) state=initial
      @10 "?" state=initial candidates:  -> unmatched emit (unmatched) state=initial [:error, "?"]
      @11 "" state=initial candidates:  -> eof emit (eof) state=initial [:EOF, ""]
    TRACE
    expect(render.call(longest, "if #x\nz")).to eq(<<~TRACE.chomp)
      @0 "if" state=initial candidates: rule 0(2/2) rule 1(2/2) -> rule 1 emit (priority) state=initial [:KEY, "if"]
      @2 " " state=initial candidates:  -> unmatched emit (unmatched) state=initial [:error, " "]
      @3 "#x" state=initial candidates: rule 2(2/2) -> rule 2 channel=:comment emit (only_match) state=initial [:COMMENT, "#x"]
      @5 "\\n" state=initial candidates: rule 3(1/1) -> rule 3 skip (only_match) state=initial
      @6 "z" state=initial candidates: rule 0(1/1) -> rule 0 emit (only_match) state=initial [:WORD, "z"]
    TRACE
  end

  it "lists the selected rule as the best candidate for every short input" do
    %i[table firstmatch].each do |backend|
      klass = Class.new(Flexr::Lexer) do
        backend backend
        rule(/a+b$/, emit: :END)
        rule(/^b+/, emit: :START)
        rule(/b/, followed_by: /a+|\n/, emit: :BEFORE)
        rule(/[\wé]/i, emit: :W)
        rule(/é+/i, emit: :E, **(backend == :table ? { priority: 2 } : {}))
        rule(/\n/, emit: :NL, channel: :lines)
        rule("<") do
          push :inner
          emit :OPEN
        end
        state(:inner, inclusive: true) do
          rule(/>a?/) { pop }
          rule(/^c/, emit: :C)
        end
      end
      inputs = (1..3).flat_map { |size| ["a", "b", "c", "É", "\n", "<", ">", "\xFF"].repeated_permutation(size).map(&:join) }
      failures = inputs.reject do |input|
        trace = Flexr::Trace.new(klass.new(input, error_mode: :token))
        same = trace.run == klass.new(input, error_mode: :token).tokens
        spans = trace.steps.map { |step| step.values_at(:byte_begin, :byte_end) }
        same && spans.flatten == [0, *spans.drop(1).flat_map { |first, _| [first, first] }, input.bytesize] && trace.steps.all? do |step|
          candidates = step[:candidates]
          next step.values_at(:reason, :action, :candidates) == ["unmatched", "emit", []] unless step[:rule]

          best = candidates.max_by { |item| [item[:total_length], item.fetch(:priority, 0), -item[:rule]] }
          ties = candidates.select { |item| item[:total_length] == best[:total_length] }
          reason = if backend == :firstmatch then "first_match"
          elsif candidates.one? then "only_match"
          elsif ties.one? then "longest"
          else best[:priority] ? "priority" : "rule_order"
          end
          best = candidates.first if backend == :firstmatch
          [*best.values_at(:rule, :length), reason] == [step[:rule], step[:byte_end] - step[:byte_begin], step[:reason]]
        end
      end
      expect([backend, failures]).to eq([backend, []])
    end
  end

  it "traces complete firstmatch candidates within the runtime step limit" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a+/, emit: :FIRST)
      rule(/(?:aa)+/, emit: :SECOND)
    end

    input = "a" * 50
    trace = Flexr::Trace.new(lexer.new(input, max_steps: 5))
    expect(trace.run).to eq([[:FIRST, input]])
    expect(trace.steps.first[:candidates].map { |candidate| candidate[:length] }).to eq([50, 50])
  end

  it "counts trailing context without consuming it and excludes false anchor matches" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/^x$/, emit: :LINE)
      rule(/a/, followed_by: /bc/, emit: :CONTEXT)
      rule(/ab/, emit: :AB)
      rule(/./, emit: :OTHER)
    end
    trace = Flexr::Trace.new(lexer.new("abcx"))
    expect(trace.run).to eq([[:CONTEXT, "a"], [:OTHER, "b"], [:OTHER, "c"], [:OTHER, "x"]])
    expect(trace.steps[0][:candidates].map { |candidate| candidate.values_at(:rule, :length, :total_length) })
      .to eq([[1, 1, 3], [2, 2, 2], [3, 1, 1]])
    expect(trace.steps.last[:candidates].map { |candidate| candidate[:rule] }).to eq([3])
  end

  it "explains shortest body ties without counting the trailing bytes toward rank" do
    lexer = Class.new(Flexr::Lexer) do
      state(:initial, inclusive: true, match: :shortest) do
        rule("a", followed_by: /b+/, emit: :CONTEXT)
        rule("a", priority: 1, emit: :PLAIN)
        rule(/ab+/, emit: :WORD)
      end
    end
    scanner = lexer.new("abbb")
    trace = Flexr::Trace.new(scanner)

    expect(scanner.next_token).to eq([:PLAIN, "a"])
    expect(trace.steps.first[:reason]).to eq("priority")
    expect(trace.steps.first[:candidates].map { |candidate| candidate.values_at(:length, :total_length) })
      .to eq([[1, 4], [1, 1], [2, 2]])

    scanner = lexer.new("abbb")
    trace = Flexr::Trace.new(scanner)
    expect(scanner.next_token(expect: %i[CONTEXT WORD])).to eq([:CONTEXT, "a"])
    expect(trace.steps.first[:reason]).to eq("shortest")
    expect(trace.steps.first[:candidates].map { |candidate| candidate[:rule] }).to eq([0, 2])
  end

  it "traces the selected shortest body without advancing a live reader" do
    lexer = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      state(:initial, inclusive: true, match: :shortest) do
        rule(/a+/, emit: :WORD)
      end
    end
    reader = Object.new
    reader.define_singleton_method(:read) do |_length|
      raise IOError, "read past the shortest match" if @read

      @read = true
      "a".b
    end
    scanner = lexer.new(reader, chunk_size: 1)
    trace = Flexr::Trace.new(scanner)

    expect(scanner.next_token).to eq([:WORD, "a"])
    expect(trace.steps.first).to include(reason: "shortest", byte_end: 1)
    expect(trace.steps.first[:candidates].map { |candidate| candidate.values_at(:length, :total_length) }).to eq([[1, 1]])
  end

  it "traces a structural newline added to parser expectations in a shortest state" do
    lexer = Class.new(Flexr::Lexer) do
      indentation newline: :NL, indent: :IN, dedent: :OUT
      state(:initial, inclusive: true, match: :shortest) do
        rule(/\n/, emit: :NL)
        rule(/a+/, emit: :WORD)
      end
    end
    scanner = lexer.new("\na")
    trace = Flexr::Trace.new(scanner)

    expect(scanner.next_token(expect: [:WORD])).to eq([:WORD, "a"])
    expect(trace.steps.first[:token]).to eq([:NL, "\n"].inspect)
    expect(trace.steps.first[:candidates].map { |candidate| candidate[:rule] }).to eq([0])
  end

  it "excludes partial UTF-8 lookahead matches from both tokens and trace candidates" do
    lexer = Class.new(Flexr::Lexer) do
      rule("x", followed_by: /y(?~ab)\xC3/n, emit: :BYTE)
      rule(/./m, emit: :OTHER)
    end
    trace = Flexr::Trace.new(lexer.new(StringIO.new("xyé"), chunk_size: 1, retain_input: false))

    expect(trace.run).to eq([[:OTHER, "x"], [:OTHER, "y"], [:OTHER, "é"]])
    expect(trace.steps.first[:candidates].map { |candidate| candidate[:rule] }).to eq([1])
  end

  it "uses saved line-start state for empty-body lookahead after discarding the previous byte" do
    lexer = Class.new(Flexr::Lexer) do
      option :allow_empty_match
      rule("\n", skip: true)
      rule(//, followed_by: /^y(?~ab)ab/, emit: :AT_LINE)
      rule(/./m, emit: :OTHER)
    end
    trace = Flexr::Trace.new(lexer.new(StringIO.new("xyab\nyab"), chunk_size: 1, retain_input: false))

    expect(trace.run).to eq([[:OTHER, "x"], [:OTHER, "y"], [:OTHER, "a"], [:OTHER, "b"],
                             [:AT_LINE, ""], [:OTHER, "a"], [:OTHER, "b"]])
    expect(trace.steps[1][:candidates].map { |candidate| candidate[:rule] }).to eq([2])
    expect(trace.steps[5][:candidates].map { |candidate| candidate[:rule] }).to eq([1, 2])
  end

  it "records each state action once, including actions that emit nothing" do
    calls = 0
    lexer = Class.new(Flexr::Lexer) do
      rule(/</) do
        calls += 1
        begin_state :word
      end
      state(:word) do
        rule(/[a-z]+/) do
          calls += 1
          emit :WORD
        end
        rule(/>/) do
          calls += 1
          begin_state :initial
        end
      end
    end
    trace = Flexr::Trace.new(lexer.new("<hi>"))
    expect(trace.run).to eq([[:WORD, "hi"]])
    expect(calls).to eq(3)
    expect(trace.steps.map { |step| step.values_at(:state, :next_state, :action) })
      .to eq([[:initial, :word, "skip"], [:word, :word, "emit"], [:word, :initial, "skip"]])
  end

  it "reports the longest consumed body when trailing-context totals are tied" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/a+/, followed_by: /a+/, emit: :A)
      rule(/a/, emit: :LAST)
    end
    trace = Flexr::Trace.new(lexer.new("aaa"))
    expect(trace.run).to eq([[:A, "aa"], [:LAST, "a"]])
    expect(trace.steps[0][:candidates][0]).to include(length: 2, trailing_length: 1, total_length: 3)
  end

  it "records EOF actions and consumed positions after less" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/ab/) do
        less(1)
        emit :A
      end
      rule(/b/, emit: :B)
      on_eof { emit :EOF }
    end
    trace = Flexr::Trace.new(lexer.new("ab"))
    expect(trace.run).to eq([[:A, "a"], [:B, "b"], [:EOF, ""]])
    expect(trace.steps[0]).to include(byte_begin: 0, byte_end: 2, next_byte: 1)
    expect(trace.steps.last).to include(byte_begin: 2, byte_end: 2, action: "emit", reason: "eof")
  end

  it "keeps firstmatch candidates before invalid UTF-8 and records error recovery" do
    lexer = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a/, emit: :A)
      rule(/abcdef/, emit: :LONG)
      rule(/./, emit: :OTHER)
    end
    trace = Flexr::Trace.new(lexer.new(StringIO.new("abcdef"), chunk_size: 1))
    trace.run
    expect(trace.steps[0][:candidates].map { |candidate| candidate[:length] }).to eq([1, 6, 1])
    trace = Flexr::Trace.new(lexer.new("a\xff".b, error_mode: :token))
    expect(trace.run).to eq([[:A, "a"], [:error, "\xff".b]])
    expect(trace.steps[0][:candidates].map { |candidate| candidate[:length] }).to eq([1, 1])
    expect(trace.steps.last).to include(bytes: [255], reason: "unmatched", action: "emit")
  end

  it "traces runtime and generated actions identically through the CLI" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "trace.flexr")
      input = File.join(directory, "input.txt")
      File.write(path, <<~RUBY)
        %%
        if  emit :IF
        [a-z]+  emit :IDENT
        [ ]+  skip
        %%
        class InputTraceFixture < Flexr::Lexer
        end
      RUBY
      File.write(input, "if hi")
      %w[table direct auto firstmatch].each do |backend|
        traces = [[], ["--generated"]].map do |mode|
          output = StringIO.new
          errors = StringIO.new
          status = Flexr::CLI.run(["trace", path, "--input-file", input, "--format", "json", "--backend", backend, *mode], out: output, err: errors)
          expect(status).to eq(0), errors.string
          JSON.parse(output.string)
        end
        expect(traces[0]).to eq(traces[1])
        expect(traces[0].fetch("steps").map { |step| step.fetch("text") }).to eq(["if", " ", "hi"])
      end
      output = StringIO.new
      errors = StringIO.new
      expect(Flexr::CLI.run(["trace", path, "--input", "if hi"], out: output, err: errors)).to eq(0), errors.string
      expect(output.string).to include('@0 "if"', "rule_order", '-> rule 0 emit', '@2 " "', 'skip')
    end
  end

  it "prints the steps before a lexical error, and only the error when there are none" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, "%%\na  emit :A\nb  { Integer(text) }\n%%\nclass FailedTraceLexer < Flexr::Lexer\nend\n")
      [[], ["--generated"]].each do |mode|
        run = lambda do |input, *options|
          output = StringIO.new
          errors = StringIO.new
          [Flexr::CLI.run(["trace", path, "--input", input, *mode, *options], out: output, err: errors), output.string, errors.string]
        end
        status, output, errors = run.call("aa?")
        expect([status, output.lines.map { |line| line[/\A@\d+ "a"/] }]).to eq([1, ['@0 "a"', '@1 "a"']])
        expect(errors).to include('unexpected input "?"')
        status, output, = run.call("a?", "--format", "json")
        expect([status, JSON.parse(output).fetch("steps").map { |step| step.fetch("token") }]).to eq([1, ['[:A, "a"]']])
        expect(run.call("?")).to match([1, "", include('unexpected input "?"')])
        expect(run.call("ab")).to match([1, start_with('@0 "a"'), %(error: ArgumentError: invalid value for Integer(): "b"\n)])
      end
    end
  end

  it "gives actions the text of a file in the lexer's encoding" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      input = File.join(directory, "input.txt")
      File.write(path, "%%\né+  { emit :E, [text, text.length] }\n%%\nclass EncodingTraceLexer < Flexr::Lexer\nend\n")
      File.write(input, "éé")
      [["--input-file", input], ["--input", "éé".dup.force_encoding(Encoding::US_ASCII)]].product([[], ["--generated"]]).each do |source, mode|
        output = StringIO.new
        expect(Flexr::CLI.run(["trace", path, *source, *mode], out: output, err: StringIO.new)).to eq(0)
        expect(output.string).to include('[:E, ["éé", 2]]')
      end
    end
  end

  it "rejects ambiguous input sources and trace-only options on other commands" do
    output = StringIO.new
    errors = StringIO.new
    expect(Flexr::CLI.run(["trace", "missing.rb", "--input", "a", "--input-file", "x"], out: output, err: errors)).to eq(2)
    expect(errors.string).to include("choose --input or --input-file")
    errors = StringIO.new
    expect(Flexr::CLI.run(["check", "missing.rb", "--input", "a"], out: output, err: errors)).to eq(2)
    expect(errors.string).to include("only valid for the trace command")
  end

  it "applies DFA limits before compilation in both tracing modes" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "limited.flexr")
      File.write(path, "%%\nabc  emit :ABC\n%%\nclass LimitedTraceFixture < Flexr::Lexer\nend\n")
      [[], ["--generated"]].each do |mode|
        output = StringIO.new
        errors = StringIO.new
        status = Flexr::CLI.run(["trace", path, "--input", "abc", "--max-dfa-states", "1", "--format", "json", *mode], out: output, err: errors)
        expect(status).to eq(1), "#{mode.inspect}: #{output.string} #{errors.string}"
        expect(JSON.parse(errors.string).first.fetch("code")).to eq("FLEXR-E006")
      end
    end
  end

  it "applies warning compilation options in both tracing modes" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "warnings.flexr")
      File.write(path, "%emits OTHER\n%%\na  emit :A\n%%\nclass WarningTraceFixture < Flexr::Lexer\nend\n")
      [[], ["--generated"]].each do |mode|
        output = StringIO.new
        errors = StringIO.new
        status = Flexr::CLI.run(["trace", path, "--input", "a", "--warn", "all", "--warn-as-error", "--format", "json", *mode], out: output, err: errors)
        expect(status).to eq(1), "#{mode.inspect}: #{output.string} #{errors.string}"
        expect(JSON.parse(errors.string).first.fetch("code")).to eq("FLEXR-W014")
      end
    end
  end

  it "resolves absolute lexer class names in both tracing modes" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "absolute.flexr")
      File.write(path, "%%\na  emit :A\n%%\nclass ::AbsoluteTraceFixture < Flexr::Lexer\nend\n")
      [[], ["--generated"]].each do |mode|
        output, errors, status = Open3.capture3(RbConfig.ruby, File.expand_path("../exe/flexr", __dir__),
                                                "trace", path, "--input", "a", "--format", "json", *mode)
        expect(status).to be_success, errors
        expect(JSON.parse(output).fetch("steps").first.fetch("text")).to eq("a")
      end
    end
  end
end
