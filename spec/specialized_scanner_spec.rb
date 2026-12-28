# frozen_string_literal: true

require "open3"
require "stringio"

RSpec.describe "specialized scanner" do
  let(:source) do
    <<~RUBY
      %backend direct
      %%
      [ ]+  skip
      [a-z]+  emit :WORD
      [0-9]+  emit :NUMBER, text.to_i
      é+  emit :WORD
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RUBY
  end

  it "scans ordinary frozen input in the generated next_token loop and still calls execute" do
    with_lexer(source) do |lexer|
      scanner = lexer.new("abc 123")
      observed = []
      scanner.define_singleton_method(:execute) do |rule|
        observed << rule.index
        super(rule)
      end
      expect(scanner).to receive(:__flexr_generated_next_token).exactly(3).times.and_call_original
      expect(scanner).not_to receive(:scan_one)
      expect(scanner.tokens).to eq([[:WORD, "abc"], [:NUMBER, 123]])
      expect(observed).to eq([1, 0, 2])
      expect(scanner.byte_pos).to eq(7)
      expect(scanner.last_location.byte_begin).to eq(4)
    end
  end

  it "collects proven actions together and preserves the final cursor and text object" do
    with_lexer(source) do |lexer|
      prefix = "abc 123 " * 20
      scanner = lexer.new("#{prefix}xyz", filename: "sample")
      calls = Hash.new(0)
      trace = TracePoint.new(:call) do |event|
        calls[event.method_id] += 1 if event.self.equal?(scanner)
      end

      tokens = trace.enable(target_thread: Thread.current) { scanner.tokens }
      expect(calls[:__flexr_generated_token_batch]).to eq(1)
      expect(calls[:scan_one]).to eq(0)
      expect(tokens).to eq(([[:WORD, "abc"], [:NUMBER, 123]] * 20) + [[:WORD, "xyz"]])
      expect(scanner.text).to equal(tokens.last.last)
      expect(scanner.last_location).to have_attributes(byte_begin: 160, byte_end: 163, column_begin: 161, column_end: 164)
      expect(scanner.next_token).to be_nil
    end
  end

  it "collects valid UTF-8 input together and keeps character columns" do
    with_lexer(source) do |lexer|
      input = "abc é 123 " * 20
      scanner = lexer.new(input)
      calls = 0
      trace = TracePoint.new(:return) do |event|
        calls += 1 if event.method_id == :__flexr_generated_token_batch && event.self.equal?(scanner) && event.return_value
      end

      tokens = trace.enable(target_thread: Thread.current) { scanner.tokens }
      reference = lexer.new(input)
      expect(calls).to eq(1)
      expect(tokens).to eq(reference.each_token.to_a)
      expect(scanner.last_location.to_h).to eq(reference.last_location.to_h)
      expect(scanner.last_location).to have_attributes(byte_begin: 219, column_begin: 200, column_end: 201)
      expect(lexer.new("#{input}\xFF".b.force_encoding(Encoding::UTF_8)).each_token.first).to eq([:WORD, "abc"])
    end
  end

  it "preserves errors, prior reads, alternate channels, and action hooks" do
    with_lexer(source) do |lexer|
      prefix = "abc 123 " * 20
      input = "#{prefix}xyz"
      expected = ([[:WORD, "abc"], [:NUMBER, 123]] * 20) + [[:WORD, "xyz"]]
      bad = lexer.new("#{prefix}!", filename: "bad")
      expect { bad.tokens }.to raise_error(Flexr::LexError) { |error| expect(error.byte_pos).to eq(160) }

      scanner = lexer.new(input)
      expect(scanner.next_token).to eq([:WORD, "abc"])
      expect(scanner.tokens).to eq(expected.drop(1))

      scanner = lexer.new(input)
      hits = []
      scanner.define_singleton_method(:emit) do |type, value|
        hits << type
        super(type, value)
      end
      expect(scanner.tokens).to eq(expected)
      expect(hits).to eq(expected.map(&:first))
      expect(lexer.new(input).tokens(channels: :all)).to eq(expected)
    end
  end

  it "collects the default channel in one batch, with other channels as trivia of struct tokens" do
    channels = source.sub("%%\n", "%%\n\"#\"[a-z]*  [channel: :comment] emit :COMMENT\n\"!\"  [channel: :mark] @marks = @marks.to_i + 1; emit :MARK\n")
    input = "abc 123 #note " * 20
    with_lexer(channels) do |lexer|
      scanner = lexer.new(input)
      calls = Hash.new(0)
      trace = TracePoint.new(:call) { |event| calls[event.method_id] += 1 if event.self.equal?(scanner) }
      expect(trace.enable(target_thread: Thread.current) { scanner.tokens }).to eq([[:WORD, "abc"], [:NUMBER, 123]] * 20)
      expect(calls[:execute]).to eq(0)
      expect(lexer.new(input).tokens(channels: :all).length).to eq(60)

      marked = lexer.new("#{input}!" * 3)
      expect(marked.tokens.length).to eq(120)
      expect(marked.instance_variable_get(:@marks)).to eq(3)
    end
    with_lexer(channels.sub("%%", "%token_kind struct\n%%")) do |lexer|
      tokens = lexer.new("#{input}x").tokens
      expect(tokens.map(&:type)).to eq((%i[WORD NUMBER] * 20) + [:WORD])
      expect(tokens[2].leading_trivia.map { |trivia| [trivia.channel, trivia.value] }).to eq([[:comment, "#note"]])
      expect(tokens[1].leading_trivia).to be_empty
    end
  end

  it "keeps exact floating values and independent mutable strings in collected tokens" do
    specification = <<~'RUBY'
      %backend direct
      %%
      [ ]+  skip
      \"[^"]*\"|z  emit :STRING, text.byteslice(1...-1)
      [+\-a-z0-9.]+  emit :NUMBER, text.to_f
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RUBY
    with_lexer(specification) do |lexer|
      prefix = %(9 42 -0 +8 12x 2.5 1e3 123 "same" "same" z "" ) * 8
      string_input = %(#{prefix}"last")
      scanner = lexer.new(string_input)
      tokens = scanner.tokens
      expect(Marshal.dump(tokens)).to eq(Marshal.dump(lexer.new(string_input).each_token.to_a))

      first, second = tokens.select { |type, value| type == :STRING && value == "same" }.map(&:last)
      expect(first).not_to equal(second)
      first.replace("changed")
      expect(second).to eq("same")
      expect(scanner.text).to eq('"last"')
      expect(scanner.text).to equal(scanner.text)
      expect(scanner.text).not_to equal(tokens.last.last)

      number_input = "#{prefix}42"
      scanner = lexer.new(number_input)
      expect(scanner.tokens.last).to eq([:NUMBER, 42.0])
      expect(scanner.text).to eq("42")
    end
  end

  it "keeps longer matches and newline locations when collecting direct tokens" do
    specification = source.sub('[ ]+', '[ \n]+').sub('é+  emit :WORD', <<~RUBY.chomp)
      "="  emit :EQ
      "=="  emit :DOUBLE_EQ
    RUBY
    with_lexer(specification) do |lexer|
      prefix = "= ==\n" * 32
      scanner = lexer.new("#{prefix}= ")
      expect(scanner.tokens).to eq(([[:EQ, "="], [:DOUBLE_EQ, "=="]] * 32) + [[:EQ, "="]])
      expect(scanner.text).to eq(" ")
      expect(scanner.last_location).to have_attributes(byte_begin: 161, byte_end: 162, line_begin: 33, column_begin: 2)
    end
  end

  it "matches the runtime lexer for skips, UTF-8, and newlines in the generated next_token loop" do
    specification = <<~'RUBY'
      %backend direct
      %%
      [ \n]+  skip
      [a-z]+  emit :WORD, text
      é+  emit :ACCENT, text
      <[a-z]*>  emit :TAG, text
      [0-9]  emit :DIGIT, text
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RUBY
    input = "ab <cd>\n123 é\n\nxyz <> é9"
    scan = lambda do |scanner|
      rows = []
      while (token = scanner.next_token)
        location = scanner.last_location
        rows << [token, location.byte_begin, location.byte_end, location.line_begin, location.line_end,
                 location.column_begin, location.column_end]
      end
      rows
    end
    runtime = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", specification))::SpecializedScannerFixture
    expected = scan.call(runtime.new(input))
    expect(expected.map(&:first)).to eq([[:WORD, "ab"], [:TAG, "<cd>"], [:DIGIT, "1"], [:DIGIT, "2"], [:DIGIT, "3"],
                                         [:ACCENT, "é"], [:WORD, "xyz"], [:TAG, "<>"], [:ACCENT, "é"], [:DIGIT, "9"]])
    with_lexer(specification) do |lexer|
      scanner = lexer.new(input)
      expect(scanner).to receive(:__flexr_generated_next_token).at_least(10).times.and_call_original
      expect(scan.call(scanner)).to eq(expected)
    end
  end

  it "keeps Trace and generated action overrides on ordinary token collection" do
    with_lexer(source) do |lexer|
      input = "abc 123 " * 20
      trace = Flexr::Trace.new(lexer.new(input))
      expect(trace.run).to eq([[:WORD, "abc"], [:NUMBER, 123]] * 20)
      expect(trace.steps.map { |step| step.fetch(:rule) }).to eq([1, 0, 2, 0] * 20)

      previous = lexer.instance_method(:__flexr_generated_execute)
      lexer.send(:define_method, :__flexr_generated_execute) do |rule|
        previous.bind_call(self, rule)
        emit(:OVERRIDE, text) if rule.index == 1
      end
      expect(lexer.new(input).tokens).to eq([[:OVERRIDE, "abc"], [:NUMBER, 123]] * 20)
    end
  end

  it "preserves filtered, streaming, mutable, UTF-8, and custom string scans through the existing matcher" do
    with_lexer(source) do |lexer|
      filtered = lexer.new("abc")
      streaming = lexer.new(StringIO.new("abc"), chunk_size: 1, retain_input: false)
      mutable = lexer.new(+"abc", freeze_input: false)
      utf8 = lexer.new("é")
      custom = lexer.new(Class.new(String).new("abc").freeze)
      [streaming, mutable, custom].each do |scanner|
        expect(scanner.send(:__flexr_generated_next_token)).to be(false)
      end
      expect(filtered.next_token(expect: [:WORD])).to eq([:WORD, "abc"])
      expect(streaming.tokens).to eq([[:WORD, "abc"]])
      expect(mutable.tokens).to eq([[:WORD, "abc"]])
      expect(utf8.tokens).to eq([[:WORD, "é"]])
      expect(custom.tokens).to eq([[:WORD, "abc"]])
    end
  end

  it "routes guarded scans and error recovery through the existing matcher" do
    with_lexer(source) do |lexer|
      guarded = lexer.new("abc", cancellation: -> { false })
      recovery = lexer.new("!abc", error_mode: :token)
      [guarded, recovery].each { |scanner| expect(scanner.send(:__flexr_generated_next_token)).to be(false) }
      expect(guarded.tokens).to eq([[:WORD, "abc"]])
      expect(recovery.tokens).to eq([[:error, "!"], [:WORD, "abc"]])
    end
  end

  it "reuses the interpreter across tokens whose trailing context has conditions" do
    specification = source.sub("[a-z]+  emit :WORD", '[a-z]+/\s(?=[0-9])  emit :WORD')
    with_lexer(specification) do |lexer|
      scanner = lexer.new("foo 12 bar 34")
      expect(Flexr::Runtime::Interpreter).to receive(:new).with(scanner).once.and_call_original
      expect(scanner.tokens).to eq([[:WORD, "foo"], [:NUMBER, 12], [:WORD, "bar"], [:NUMBER, 34]])
    end
  end

  it "keeps the fast loop beside conditional rules and scans only their tokens with the interpreter" do
    {
      "^abc  emit :HEAD" => [:HEAD, "abc"], "abc$  emit :LAST" => [:WORD, "abc"], "abc\\b  emit :EXACT" => [:EXACT, "abc"],
      "abc(?=\\s)  emit :SPACED" => [:SPACED, "abc"], "abc/\\s  emit :TRAILED" => [:TRAILED, "abc"],
      "(?<!x)abc  emit :PLAIN" => [:PLAIN, "abc"]
    }.each do |rule, first|
      ["%backend direct", "%backend table"].each do |backend|
        with_lexer(source.sub("%backend direct", backend).sub("[a-z]+  emit :WORD", "#{rule}\n[a-z]+  emit :WORD")) do |lexer|
          expect(lexer.private_method_defined?(:__flexr_generated_next_token)).to be(true)
          scanner = lexer.new("abc 12 xyz 34")
          expect(scanner).to receive(:scan_one).at_most(:twice).and_call_original
          expect([rule, scanner.tokens]).to eq([rule, [first, [:NUMBER, 12], [:WORD, "xyz"], [:NUMBER, 34]]])
        end
      end
    end
  end

  it "keeps rules with named captures in the stable loop" do
    ["%backend direct", "%backend table"].each do |backend|
      rules = <<~'RUBY'
        ^\#.*  emit :COMMENT
        (?<key>[a-z]+)=(?<value>[0-9]+)  emit :PAIR, captures
        [a-z]+  emit :WORD, captures
        \n  skip
      RUBY
      with_lexer(source.sub("%backend direct", backend).sub("[a-z]+  emit :WORD\n", rules)) do |lexer|
        scanner = lexer.new("ab=12 cd\n#x\n" * 32)
        expect(scanner).to receive(:scan_one).at_most(:twice).and_call_original
        expect(scanner.tokens).to eq([[:PAIR, {key: "ab", value: "12"}], [:WORD, {}], [:COMMENT, "#x"]] * 32)
      end
    end
  end

  it "stops the stable loop at the first match in shortest-match states" do
    shortest = <<~SPEC
      %backend direct
      %x BODY
      %shortest BODY
      %%
      "<"  push_state :BODY; emit :OPEN
      [a-z]+  emit :WORD
      <BODY>^"--"  emit :RULE
      <BODY>"-"  emit :DASH
      <BODY>[a-z]+  emit :CHAR
      <BODY>">"  pop_state; emit :CLOSE
      [ \\n]+  skip
      <BODY>\\n  skip
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    SPEC
    expected = [[:WORD, "ab"], [:OPEN, "<"], [:CHAR, "a"], [:CHAR, "b"], [:DASH, "-"], [:DASH, "-"], [:DASH, "-"], [:CLOSE, ">"]]
    expect_stable_loop(shortest, "ab <ab-\n--> " * 16, expected * 16)
  end

  it "keeps the stable loop under indentation" do
    layout = <<~SPEC
      %backend direct
      %indentation newline: :NL, indent: :IN, dedent: :OUT, brackets: ["()"]
      %%
      \\n  emit :NL
      [a-z]+  emit :WORD
      [()]  emit :BRACKET
      [ ]+  skip
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    SPEC
    expected = [[:WORD, "a"], [:NL, "\n"], [:IN, nil], [:WORD, "b"], [:BRACKET, "("], [:WORD, "c"], [:BRACKET, ")"],
                [:NL, "\n"], [:OUT, nil]]
    expect_stable_loop(layout, "a\n  b (\nc)\n\n" * 16, expected * 16)
  end

  it "omits the stable loop for previous-token rules beside trailing context" do
    with_lexer(source.sub("[0-9]+  emit :NUMBER, text.to_i", "[0-9]+/x  [after_token: :WORD] emit :NUMBER")) do |lexer|
      expect(lexer.private_method_defined?(:__flexr_generated_next_token)).to be(false)
    end
  end

  it "keeps the stable loop beside features that only some rules use" do
    {
      '"#"[a-z]*  [channel: :comment] emit :COMMENT' => [],
      '"#"  more' => [[:WORD, "#abc"]],
      '"#"[a-z]+  less(1)' => [[:WORD, "abc"]],
      '"#"  emit :BODY, scan_until("c")' => [[:BODY, "ab"]],
      '"#"[a-z]+  reject!' => [[:HASH, "#"], [:WORD, "abc"]],
      '"#"  push_input("in")' => [[:WORD, "in"], [:WORD, "abc"]]
    }.each do |rule, tokens|
      expect_stable_loop(source.sub("[a-z]+", "#{rule}\n\"#\"  emit :HASH\n[a-z]+"), "12 #abc " * 32, [[:NUMBER, 12], *tokens] * 32)
    end
    expect_stable_loop(source.sub("[a-z]+", "<<EOF>>  emit :EOF\n[a-z]+"), "12 " * 64, ([[:NUMBER, 12]] * 64) << [:EOF, ""])
    filtered = source.sub("[0-9]+", "[0-9]+  [not_after_token: :WORD] emit :FIRST\n[0-9]+")
    expect_stable_loop(filtered, "1 2 ab 3 " * 32, [[:FIRST, "1"], [:FIRST, "2"], [:WORD, "ab"], [:NUMBER, 3]] * 32)
    expect_stable_loop(source.sub("%%", "%keywords WORD \"if\"\n%%"), "if in " * 32, [[:IF, "if"], [:WORD, "in"]] * 32)
  end

  it "batches small default and auto tables and keeps the cursor on the last match" do
    ["", "%backend auto"].each do |backend|
      with_lexer(source.sub("%backend direct", backend)) do |lexer|
        scanner = lexer.new("abc 123 " * 32)
        expect(scanner.send(:__flexr_generated_token_batch)).to eq([[:WORD, "abc"], [:NUMBER, 123]] * 32)
        expect(scanner.byte_pos).to eq(256)
        expect(scanner.text).to eq(" ")
      end
    end
  end

  it "uses the stable loop across state changes and runs opaque actions just once" do
    specification = source.sub("%backend direct\n%%", <<~'RUBY')
      %x comment
      %%
      "#"  push_state :comment
      <comment>[a-z]+  emit :COMMENT, [text.upcase, line]
      <comment>\n  pop_state
    RUBY
    with_lexer(specification) do |lexer|
      scanner = lexer.new("abc#hi\n123 " * 32)
      expect(scanner).not_to receive(:scan_one)
      expected = (1..32).flat_map { |line| [[:WORD, "abc"], [:COMMENT, ["HI", line]], [:NUMBER, 123]] }
      expect(scanner.tokens).to eq(expected)
      expect(scanner.state).to eq(:initial)
      expect(scanner.line).to eq(33)
    end
  end

  it "falls back at memoized suffixes without rescanning a long failed tail for each token" do
    specification = source.sub("[a-z]+  emit :WORD", <<~RUBY)
      "a"  emit :A
      a*b  emit :AB
    RUBY
    with_lexer(specification) do |lexer|
      input = ("a" * 512).freeze
      scanner = lexer.new(input)
      expect(lexer.private_method_defined?(:__flexr_generated_next_token)).to be(true)
      reads = 0
      trace = TracePoint.new(:c_call) { |event| reads += 1 if event.method_id == :getbyte && event.self.equal?(input) }
      expect(trace.enable { scanner.tokens }).to eq([[:A, "a"]] * 512)
      expect(reads).to be <= input.bytesize * 8
      expect(lexer.new("#{input}b").tokens).to eq([[:AB, "#{input}b"]])
    end
  end

  it "batches a simple prefix without replaying opaque actions" do
    specification = source.sub("text.to_i", "(@count = @count.to_i + 1)")
    with_lexer(specification) do |lexer|
      scanner = lexer.new("#{'abc ' * 64}1 abc 2")
      calls = []
      trace = TracePoint.new(:call) { |event| calls << event.method_id if event.self.equal?(scanner) }
      tokens = trace.enable { scanner.tokens }
      expect(tokens).to eq(([[:WORD, "abc"]] * 64) + [[:NUMBER, 1], [:WORD, "abc"], [:NUMBER, 2]])
      expect(calls.count(:execute)).to be < 10
      expect(scanner.text).to eq("2")
    end
  end

  it "continues the batch after tokens that need next_token" do
    specification = <<~'RULES'
      %s text
      %%
      ^[a-z]+:  emit :KEY
      run/!  emit :CALL
      ;$  emit :EOL
      [a-z]+  emit :WORD
      "<"  push_state :text; emit :OPEN, line
      <text>">"  pop_state; emit :CLOSE, last_location.column_begin
      [ \n]+  skip
      é  skip
      .  emit(:CHAR, text)
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    cursor = %i[@position @match_start @match_end @text_start @text_line @text_column @line @column @bol @state]
    collect = lambda do |lexer|
      tokens = []
      while (token = lexer.next_token)
        tokens << token
      end
      tokens
    end
    %w[array struct].product(%w[table direct]).each do |kind, backend|
      with_lexer("%token_kind #{kind}\n%backend #{backend}\n#{specification}") do |lexer|
        input = "key: a é b c d ; e f g ;\n<a b\nc d e f> run! g h i j k l m n o p q r s t\n" * 20
        batched, separate = Array.new(2) { lexer.new(input) }
        calls = 0
        trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :next_token }

        tokens = trace.enable { batched.tokens }
        expect(tokens).to eq(collect.call(separate))
        expect(calls).to be < tokens.size / 2
        expect(cursor.map { |name| batched.instance_variable_get(name) })
          .to eq(cursor.map { |name| separate.instance_variable_get(name) })
      end
    end
  end

  it "reads literals and comments that may have no end without the memoizing scanner" do
    specification = <<~'RULES'
      %%
      "/*"([^*]|\*+[^*/])*\*+"/"  skip
      '([^']|'')*'  emit :STRING
      [a-z]+  emit :WORD
      [/*]  emit :OPERATOR
      [ \n]+  skip
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    %w[table direct].each do |backend|
      with_lexer("%backend #{backend}\n#{specification}") do |lexer|
        input = "a / b /* #{'long * comment ' * 20}*/ * 'it''s' /* c */\n" * 20
        %i[tokens next_token].each do |method|
          scanner = lexer.new(input)
          calls = 0
          trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :scan_one }
          tokens = trace.enable { method == :tokens ? scanner.tokens : Array.new(100) { scanner.next_token } }

          expect(tokens).to eq([[:WORD, "a"], [:OPERATOR, "/"], [:WORD, "b"], [:OPERATOR, "*"], [:STRING, "'it''s'"]] * 20)
          # The first comments are longer than the text before them, out of 80 matches that may have no end.
          expect(calls).to be < 5
        end
        expect(lexer.new("a /* b * c").then { |scanner| Array.new(6) { scanner.next_token } })
          .to eq([[:WORD, "a"], [:OPERATOR, "/"], [:OPERATOR, "*"], [:WORD, "b"], [:OPERATOR, "*"], [:WORD, "c"]])
      end
    end
  end

  it "batches values that only read the matched text" do
    specification = <<~'RULES'
      %x string
      %%
      "if"|"else"  emit :KEYWORD, text.to_sym
      [a-z]+  emit :IDENT, "#{text}:#{text[0]}"
      '[^']*'  { emit(:STRING, text[1...-1]) }
      \"  begin_state :string; skip
      <string>[^"]+  emit :QUOTED, text.strip.upcase
      <string>\"  begin_state :initial; emit :END, 1
      "$"[a-z]+  emit :VARIABLE, text[1..].reverse
      0x[0-9a-f]+  emit :HEX, Integer(text)
      [0-9]+  emit :NUMBER, text.unpack1("a*")
      [ \n]+  skip
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    with_lexer(specification) do |lexer|
      scanner = lexer.new("#{"if else 'b ' \"  c\"\n" * 20}$ab 0x1f ab 'é' 12")
      calls = 0
      trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :next_token }
      expected = [%i[KEYWORD if], %i[KEYWORD else], [:STRING, "b "], [:QUOTED, "C"], [:END, 1]] * 20

      expect(trace.enable { scanner.tokens }).to eq(expected + [[:VARIABLE, "ba"], [:HEX, 31], [:IDENT, "ab:a"], [:STRING, "é"], [:NUMBER, "12"]])
      # Flexr does not know the effects of unpack1.
      expect(calls).to eq(2)
      expect(scanner.text).to eq("12")
    end
  end

  it "scans at full speed between errors in every recovery mode" do
    specification = <<~'RULES'
      %%
      "("[^)]*")"  emit :GROUP
      [a-zé]+  emit :WORD
      [ \n]+  skip
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    with_lexer(specification) do |lexer|
      input = "#{"ab (c d) é\n" * 40}あ ( x"
      words = [[:WORD, "ab"], [:GROUP, "(c d)"], [:WORD, "é"]] * 40
      errors = "あ(".b.each_char.map { |byte| [:error, byte] }
      lines = []
      handler = lambda do |error|
        lines << [error.line, error.byte_pos]
        :skip
      end
      { { error_mode: :token } => errors, { error_mode: :panic } => [], { on_error: handler } => [] }.each do |options, expected|
        scanner = lexer.new(input, **options.except(:on_error))
        scanner.on_error = options[:on_error] if options.key?(:on_error)
        calls = 0
        trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :scan_one }
        tokens = trace.enable { scanner.tokens }.map { |type, text| [type, type == :error ? text.b : text] }

        expect(tokens).to eq(words + expected + [[:WORD, "x"]])
        expect(calls).to be < 10
      end
      start = input.bytesize - 7
      expect(lines).to eq([start, start + 1, start + 2, start + 4].map { |position| [41, position] })
    end
  end

  it "changes states without leaving the batch" do
    specification = <<~'RULES'
      %x string comment
      %%
      "("  push :string; emit :OPEN
      <string>"("  { emit :OPEN; push_state :string }
      <string>")"  pop; emit(:CLOSE, text)
      <string>[^()]+  emit :TEXT
      "/*"  begin_state :comment
      <comment>"*/"  begin_state(:initial); skip
      <comment>[^*]+|"*"  skip
      \b[a-z]+  emit :WORD
      [ \n]+  skip
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    collect = lambda do |lexer|
      tokens = []
      while (token = lexer.next_token)
        tokens << token
      end
      tokens
    end
    %w[array struct].product(%w[table direct]).each do |kind, backend|
      with_lexer("%token_kind #{kind}\n%backend #{backend}\n#{specification}") do |lexer|
        input = "a (é (b\nc) d) /* x * y\n */ e\n" * 20
        batched = lexer.new(input)
        calls = 0
        trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :next_token }
        expected = collect.call(lexer.new(input))

        expect(trace.enable { batched.tokens }).to eq(expected)
        expect(calls).to eq(1)

        nested = "#{input}((("
        [-> { lexer.new(nested, max_state_stack: 2).tokens }, -> { collect.call(lexer.new(nested, max_state_stack: 2)) }].each do |scan|
          expect(&scan).to raise_error(Flexr::Runtime::StateStackOverflowError) { |error| expect(error.byte_pos).to eq(nested.bytesize) }
        end

        counting = lexer.new(input)
        pushed = []
        counting.define_singleton_method(:push) { |name| pushed << super(name) }
        expect(counting.tokens).to eq(expected)
        expect(pushed.size).to eq(20)
      end
    end
  end

  it "keeps lexers that change states out of parallel scans" do
    with_lexer("%x text\n%%\n[a-z]+  emit :WORD\n\"<\"  begin_state :text; emit :OPEN\n<text>[^>]+  emit :TEXT\n" \
               "<text>\">\"  begin_state :initial; emit :CLOSE\n%%\nclass SpecializedScannerFixture < Flexr::Lexer\nend\n") do |lexer|
      input = "ab<cd\nef>" * 100
      expect(Ractor).not_to receive(:new)
      expect(lexer.parallel_tokens(input, workers: 3, min_bytes: 0)).to eq(lexer.new(input).tokens)
    end
  end

  it "resolves conditions after a match without leaving the batch" do
    rules = <<~'RULES'
      foo\b  emit :FOO
      (?<=;)bar  emit :BAR
      ^[0-9]+  emit :LINE
      ;$  emit :END
      [a-z]+(?!:)  emit :WORD
      é+\b  emit :ACCENT
      (.|\n)  emit :ANY
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    input = "foo foobar food;bar 12;\n34 bar: ;foo;\n;\néé éa foo" * 10
    reference = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", "%%\n#{rules}"))::SpecializedScannerFixture
    expected = reference.new(input).tokens
    expect(expected.map(&:first).uniq).to contain_exactly(:FOO, :BAR, :LINE, :END, :WORD, :ACCENT, :ANY)

    %w[table direct].each do |backend|
      with_lexer("%backend #{backend}\n%%\n#{rules}") do |lexer|
        calls = 0
        trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :next_token }
        scanner = lexer.new(input)

        expect(trace.enable { scanner.tokens }).to eq(expected)
        # Only the ten "bar:" need the general scan, which shortens them to "ba".
        expect(calls).to be <= 11
        expect([scanner.byte_pos, scanner.line, scanner.text]).to eq([input.bytesize, 31, "foo"])
      end
    end
  end

  it "resolves trailing context without leaving the batch" do
    rules = <<~'RULES'
      foo/bar  emit :HEAD
      a+/b+  emit :RUN
      [a-z]+/[ ;]  emit :CLOSED
      [a-z]+(?!:)  emit :WORD
      ^[0-9]+/\.  emit :LINE
      [0-9]+  emit :INT
      é+/é  emit :ACCENT
      -/(-+>)  emit :DASH
      --  emit :PAIR
      (.|\n)  emit :ANY
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    input = "foobar1 foo aabbb2 aab; word:12.5\n34.5 ab ----> -- ééé foobarbaz;" * 10
    long = "aa#{'b' * 100} foobar " * 10
    reference = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", "%%\n#{rules}"))::SpecializedScannerFixture
    expected = reference.new(input).tokens
    expect(expected.map(&:first).uniq)
      .to contain_exactly(:HEAD, :RUN, :CLOSED, :WORD, :LINE, :INT, :ACCENT, :DASH, :PAIR, :ANY)

    %w[table direct].each do |backend|
      with_lexer("%backend #{backend}\n%%\n#{rules}") do |lexer|
        calls = 0
        trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :scan_one }

        expect(trace.enable { lexer.new(input).tokens }).to eq(expected)
        expect(calls).to be <= 1
        expect(lexer.new(long).tokens).to eq(reference.new(long).tokens)
        [reference, lexer].each do |target|
          expect { target.new(input, max_lookahead_size: 2).tokens }.to raise_error(Flexr::Runtime::LookaheadTooLargeError)
        end
      end
    end
  end

  it "reports lookahead beyond its limit even when a longer text wins" do
    with_lexer("%%\nx(?=yyyyy)  emit :X\n[a-z]+  emit :WORD\n[ ]+  skip\n%%\nclass SpecializedScannerFixture < Flexr::Lexer\nend\n") do |lexer|
      input = "ab xyyyyy " * 20

      expect(lexer.new(input).tokens.size).to eq(40)
      expect { lexer.new(input, max_lookahead_size: 3).tokens }.to raise_error(Flexr::Runtime::LookaheadTooLargeError)
    end
  end

  it "batches struct tokens with the locations and cursor of separate next_token calls" do
    source = <<~'RULES'
      %token_kind struct
      %%
      [ \n]+  skip
      é\n?  skip
      [a-z]+  emit :WORD
      [0-9]+  emit :INT, text.to_i
      [字句\n]+  emit :KANJI
      \"[^\"]*\"  emit :STRING, text.byteslice(1...-1)
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    cursor = %i[@position @match_start @match_end @text_start @text_line @text_column @line @column @bol]
    with_lexer(source) do |klass|
      ["ab 12\n\"x\ny\" cd\n\n", "ab é\n字句 12\n字 é\"é\n字\" cd"].each do |part|
        input = (part * 20).freeze
        batched = klass.new(input, filename: +"input.rb")
        separate = klass.new(input, filename: "input.rb")
        expected = []
        while (token = separate.next_token)
          expected << token
        end

        expect(klass.new(input).send(:__flexr_generated_token_batch).size).to eq(expected.size)
        expect(batched.tokens).to eq(expected)
        expect(cursor.map { |name| batched.instance_variable_get(name) })
          .to eq(cursor.map { |name| separate.instance_variable_get(name) })
        expect(batched.last_location.to_h.except(:filename)).to eq(separate.last_location.to_h.except(:filename))
      end
      klass.define_method(:last_location) { super().with(filename: "hook") }
      expect(klass.new("ab " * 60).tokens.map { |item| item.location.filename }.uniq).to eq(["hook"])
    end
  end

  it "resumes runtime batches after rules that need next_token" do
    cursor = %i[@position @match_start @match_end @text_start @text_line @text_column @line @column @bol]
    collect = lambda do |lexer|
      tokens = []
      while (token = lexer.next_token)
        tokens << token
      end
      tokens
    end
    %i[array struct].each do |kind|
      klass = Class.new(Flexr::Lexer) do
        token_kind kind
        rule(/[ \n]+/, skip: true)
        rule(/é\n?/, skip: true)
        rule(/[a-z]+/, emit: :WORD)
        rule(/"[^"]*"/, emit: :STRING)
        rule(/[A-Z]+/) { emit :UPPER, text.downcase }
        on_eof { emit :EOF, nil }
      end
      ascii = "ab \"x\ny\" cd\n" * 40
      ["#{ascii}AB cd", "ab é\n\"字\n句\" é cd\n" * 40, "#{ascii}!ab", "#{ascii}AB é\n" * 3].each do |input|
        batched, separate = Array.new(2) { klass.new(input, filename: +"input.rb", error_mode: :token) }

        executed = 0
        trace = TracePoint.new(:call) { |event| executed += 1 if event.method_id == :execute }
        tokens = trace.enable { batched.tokens }

        expect(tokens).to eq(collect.call(separate))
        expect(executed).to be <= 6
        expect(cursor.map { |name| batched.instance_variable_get(name) })
          .to eq(cursor.map { |name| separate.instance_variable_get(name) })
      end
      expect { klass.new("#{ascii}!").tokens }
        .to raise_error(Flexr::LexError) { |error| expect([error.byte_pos, error.line]).to eq([ascii.bytesize, 81]) }

      hooked = klass.new(ascii)
      types = []
      hooked.define_singleton_method(:emit) do |type, value = text|
        types << type
        super(type, value)
      end
      hooked.tokens
      expect(types.size).to eq(121)
    end
  end

  it "batches the first tokens of a process, also after rules that change the state" do
    script = <<~'RUBY'
      require "flexr"
      class StatesLexer < Flexr::Lexer
        rule(/[a-z]+/, emit: :WORD)
        rule(/ +/, skip: true)
        rule(/"/) { push :STRING; skip }
        state(:STRING) do
          rule(/"/) { pop; emit :END }
          rule(/[^"\\]/, emit: :CHAR)
          rule(/\\./, emit: :ESCAPE)
        end
      end
      executed = 0
      trace = TracePoint.new(:call) { |event| executed += 1 if event.method_id == :execute }
      tokens = trace.enable { StatesLexer.new("#{'ab ' * 100}\"#{'x\\n' * 100}\"#{' cd' * 100}").tokens }
      p executed, tokens.map(&:first).tally
    RUBY
    output, error, status = Open3.capture3(RbConfig.ruby, "-W0", "-Ilib", "-e", script)

    expect(status).to be_success, error
    executed, types = output.lines(chomp: true)
    expect(executed.to_i).to be <= 4
    expect(types).to eq({ WORD: 200, CHAR: 100, ESCAPE: 100, END: 1 }.inspect)
  end

  it "batches runtime tokens of rules with conditions or filters" do
    rules = {
      word_boundary: proc { rule(/if\b/, emit: :IF) }, line_start: proc { rule(/^[a-z]+/, emit: :FIRST) },
      line_end: proc { rule(/[a-z]+$/, emit: :LAST) }, lookbehind: proc { rule(/(?<=\()[a-z]+/, emit: :ARGUMENT) },
      lookahead: proc { rule(/[a-z]+(?=\()/, emit: :CALL) },
      filter: proc { rule(/if/, not_after_token: %i[WORD BANG], emit: :IF) },
      filtered_condition: proc { rule(/if\b/, after_token: [nil, :PAREN], emit: :IF) },
      trailing: proc { rule(/[a-z]+/, followed_by: /\(/, emit: :CALL) },
      firstmatch: proc do
        backend :firstmatch
        rule(/^if/, emit: :FIRST)
        rule(/[a-z]+$/, emit: :LAST)
      end,
      keywords: proc { keywords({ "if" => :IF, "ifé" => :WORD_IF }, among: :WORD) },
      filtered_keywords: proc do
        keywords({ "if" => :IF }, among: :WORD)
        rule(/x/, not_after_token: %i[IF PAREN], emit: :X)
        rule(/[a-z]+/, after_token: :IF, emit: :CONDITION)
      end
    }
    rules.each do |name, definition|
      %i[array struct].each do |kind|
        klass = Class.new(Flexr::Lexer) do
          token_kind kind
          class_eval(&definition)
          rule(/[a-zé]+/, emit: :WORD)
          rule(/[()]/, emit: :PAREN)
          rule(/[ \n]+/, skip: true)
          rule(/!/) { emit :BANG }
        end
        input = "if ifé f(if) x!\nab if\n" * 40
        separate = klass.new(input)
        expected = []
        while (token = separate.next_token)
          expected << token
        end
        executed = 0
        trace = TracePoint.new(:call) { |event| executed += 1 if event.method_id == :execute && event.defined_class == Flexr::Runtime }
        tokens = trace.enable { klass.new(input).tokens }

        expect(tokens).to eq(expected), name.to_s
        expect(executed).to be <= 40, name.to_s
      end
    end
  end

  it "tries firstmatch rules once at each unmatched byte" do
    klass = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/[a-z]+/, emit: :WORD)
      rule(/ +/, skip: true)
      rule(%r{/\*([^*]|\*+[^*/])*\*+/}, emit: :COMMENT)
    end
    input = "ab ! cd /" * 60
    klass.new("a").tokens
    %i[token panic].each do |mode|
      attempts = 0
      trace = TracePoint.new(:call) { |event| attempts += 1 if event.method_id == :scan_plain_rules }
      tokens = trace.enable { klass.new(input, error_mode: mode).tokens }

      expect(tokens).to eq(klass.new(input, error_mode: mode).each_token.to_a)
      expect(attempts).to be <= 7 * 60
    end
  end

  it "calls on_error in firstmatch batches as next_token does" do
    klass = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/[a-z]+/, emit: :WORD)
      rule(/ +/, skip: true)
      state(:OTHER) { rule(/[a-z !]+/, emit: :REST) }
    end
    handlers = {
      skip: ->(_lexer) { :skip },
      token: ->(_lexer) { :token },
      halt: ->(_lexer) { :halt },
      raise: ->(_lexer) { :raise },
      invalid: ->(_lexer) { :unknown },
      state: ->(lexer) { lexer.begin_state(:OTHER) && :skip },
      stop: ->(_lexer) { raise StopIteration }
    }
    handlers.each do |name, handler|
      results = %i[tokens each_token].map do |entry|
        errors = []
        lexer = klass.new("ab cd ef gh ij ! kl " * 30)
        lexer.on_error = lambda do |error|
          errors << [error.message, error.byte_pos, error.line]
          handler.call(lexer)
        end
        tokens = begin
          lexer.public_send(entry).to_a
        rescue Flexr::Error => e
          e.class
        end
        [tokens, errors]
      end
      expect(results.first).to eq(results.last), name.to_s
    end
  end

  it "batches runtime tokens of shortest-match states" do
    klass = Class.new(Flexr::Lexer) do
      rule(/<%/) { push :CODE; emit :OPEN } # rubocop:disable Style/Semicolon
      rule(/[^<]+/, emit: :TEXT)
      state(:CODE, match: :shortest) do
        rule(/%>/) { pop; emit :CLOSE } # rubocop:disable Style/Semicolon
        rule(/[a-zé]+[ ;]/, emit: :WORD)
        rule(/[0-9]+/, emit: :DIGIT)
        rule(/ /, skip: true)
      end
    end
    input = "text <%#{'ab; é 12 ' * 60}%> text"
    executed = 0
    trace = TracePoint.new(:call) { |event| executed += 1 if event.method_id == :execute }
    tokens = trace.enable { klass.new(input).tokens }

    expect(tokens.map(&:first).tally).to eq({ TEXT: 2, OPEN: 1, WORD: 120, DIGIT: 120, CLOSE: 1 })
    expect(tokens).to eq(klass.new(input).each_token.to_a)
    expect(executed).to be <= 6
  end

  it "finds keywords of runtime batches in BINARY input" do
    klass = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      keywords({ "\"é\"" => :ACCENT }, among: :STRING)
      rule(/"[^"]*"/, emit: :STRING)
      rule(/ +/, skip: true)
    end

    expect(klass.new("\"é\" \"e\" ".b * 40).tokens.map(&:first).tally).to eq({ ACCENT: 40, STRING: 40 })
  end

  it "reads unfinished literals once in lexers with followed_by:" do
    klass = Class.new(Flexr::Lexer) do
      rule(/zz/, followed_by: / q/, emit: :MARK)
      rule(/[a-z]+/, emit: :WORD)
      rule(/ +/, skip: true)
      rule(%r{/\*([^*]|\*+[^*/])*\*+/}, emit: :COMMENT)
    end
    klass.new("a").tokens
    transitions = [50, 100].map do |count|
      calls = 0
      trace = TracePoint.new(:call) { |event| calls += 1 if event.method_id == :transition }
      tokens = trace.enable { klass.new("a b /* " * count, error_mode: :token).tokens }
      expect(tokens.size).to eq(count * 4)
      calls
    end

    expect(transitions.last).to be < transitions.first * 3
  end

  it "leaves the runtime batch when a block replaces a method of its lexer" do
    klass = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule(/ +/, skip: true)
      rule(/!/) do
        define_singleton_method(:emit) { |type, value = text| super(type, value.upcase) }
        skip
      end
    end

    expect(klass.new("#{'ab ' * 100}! #{'cd ' * 100}").tokens).to eq(([[:WORD, "ab"]] * 100) + ([[:WORD, "CD"]] * 100))
  end

  it "locates struct tokens that start inside a character for BINARY lexers" do
    specification = <<~'RULES'
      %encoding BINARY
      %token_kind struct
      %%
      [a-z]+  emit :WORD
      \xE3  emit :LEAD
      [\x80-\xBF]+\n?  emit :TAIL
      \n  skip
      %%
      class SpecializedScannerFixture < Flexr::Lexer
      end
    RULES
    runtime = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      token_kind :struct
      rule(/[a-z]+/n, emit: :WORD)
      rule(/\xE3/n, emit: :LEAD)
      rule(/[\x80-\xBF]+\n?/n, emit: :TAIL)
      rule(/\n/n, skip: true)
    end
    with_lexer(specification) do |generated|
      [runtime, generated].each do |lexer|
        input = "abあ\nあ\n" * 40
        scanner = lexer.new(input)
        separate = []
        while (token = scanner.next_token)
          separate << token
        end

        expect(lexer.new(input).tokens).to eq(separate)
        expect(separate.last.location.line_begin).to eq(80)
      end
    end
  end

  it "keeps lexers in one class while checking them for replaced methods" do
    klass = Class.new(Flexr::Lexer) { rule(/[a-z ]/, emit: :CHAR) }
    lexer = klass.new("ab " * 100)
    lexer.tokens

    expect(ObjectSpace.each_object(klass.singleton_class).to_a).to eq([klass])
  end

  it "batches uppercase conversions without losing the original text" do
    specification = source.sub("text.to_i", "text.upcase").sub("[0-9]+", "[0-9][a-z]+")
    with_lexer(specification) do |lexer|
      scanner = lexer.new("#{'abc 7x ' * 32}8y")
      expect(scanner.send(:__flexr_generated_token_batch)).to eq(([[:WORD, "abc"], [:NUMBER, "7X"]] * 32) + [[:NUMBER, "8Y"]])
      expect(scanner.text).to eq("8y")
    end
  end

  def expect_stable_loop(specification, input, tokens)
    ["%backend direct", "%backend table"].each do |backend|
      with_lexer(specification.sub("%backend direct", backend)) do |lexer|
        expect(lexer.private_method_defined?(:__flexr_generated_next_token)).to be(true)
        expect(lexer.new(input).tokens).to eq(tokens)
      end
    end
  end

  def with_lexer(source)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, source)
      namespace = Flexr::Source.load_ruby(Flexr::Generator.new(path).generate)
      yield namespace::SpecializedScannerFixture
    end
  end
end
