# frozen_string_literal: true

require "stringio"

RSpec.describe "state diagnostic locations" do
  around do |example|
    Dir.mktmpdir("flexr-state-locations") do |directory|
      @path = File.join(directory, "lexer.flexr")
      @output_path = File.join(directory, "lexer.rb")
      example.run
    end
  end

  def write_spec(body)
    @class_source = "class StateLocationFixture < Flexr::Lexer"
    @source = "# UTF-8: é\n#{body}\n%%\n#{@class_source}\nend\n"
    File.binwrite(@path, @source)
  end

  def span(fragment)
    offset = @source.b.index(fragment.b)
    [offset, offset + fragment.bytesize]
  end

  def check(*args)
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(["check", @path, "--format", "json", *args], out: output, err: errors)
    [status, JSON.parse(output.string + errors.string)]
  end

  it "locates empty states at their shared declaration" do
    statement = "%x empty other"
    write_spec("%x outer\n#{statement}\n%%\na  skip\n<outer>b  skip")

    status, diagnostics = check
    warnings = diagnostics.select { |item| item.fetch("code") == "FLEXR-W002" }

    expect(status).to eq(0)
    expect(warnings.map { |item| item.fetch("message") })
      .to eq(["state :empty has no rules", "state :other has no rules"])
    expect(warnings.map { |item| item["location"] }).to eq([span(statement), span(statement)])

    generator = Flexr::Generator.new(@path, output: @output_path)
    generator.generate
    generated_warnings = generator.diagnostics.select { |item| item.code == "FLEXR-W002" }
    expect(generated_warnings.map(&:location)).to eq([span(statement), span(statement)])

    klass = load_fixture(@output_path)::StateLocationFixture
    expect(klass.__flexr_compiled.diagnostics.select { |item| item.code == "FLEXR-W002" }.map(&:to_h))
      .to eq(generated_warnings.map(&:to_h))
  end

  it "locates actions that enter undefined states" do
    typo = "a  { push_state :coment }"
    block = "b  {\n  # push :other\n  value = text\n  self.state = :missing\n  emit :B, value\n}"
    eof = "<<EOF>>  { begin_state(:gone); skip }"
    write_spec("%x comment\n%%\n#{typo}\n#{block}\nc  { push :comment; begin_state :initial }\n" \
               "d  { emit :D, stack.push(:other) }\n<comment>e  pop\n#{eof}")

    status, diagnostics = check
    warnings = diagnostics.select { |item| item.fetch("code") == "FLEXR-W028" }

    expect(status).to eq(0)
    expect(warnings.map { |item| [item.fetch("message"), item["location"]] }).to eq([
      ["action enters undefined state :coment", span(typo)],
      ["action enters undefined state :missing", span("b  {")],
      ["action enters undefined state :gone", span(eof)]
    ])
    expect(check("--warn-as-error").first).to eq(1)
    expect { Flexr::Generator.new(@path, options: { warn_as_error: true }).generate }
      .to raise_error(Flexr::CompileError) { |error| expect(error.diagnostic.code).to eq("FLEXR-W028") }
  end

  it "finds undefined states in conditional actions and suggests the name" do
    write_spec("%x COMMENT\n%%\na  { if text == 'a' then push :COMENT else begin_state(:INITIAL) end }\n" \
               "b  { text == 'b' ? push(:One) : pop }\nc  { emit :C, { then: :push }; @a.push(:other) }\n<COMMENT>d  pop")
    warnings = check.last.select { |item| item.fetch("code") == "FLEXR-W028" }
    expect(warnings.map { |item| item.values_at("message", "help") }).to eq([
      ["action enters undefined state :COMENT", "did you mean :COMMENT?"],
      ["action enters undefined state :INITIAL", "write :initial for the state in which a lexer starts"],
      ["action enters undefined state :One", "declare the state with %x or %s, or correct its name"]
    ])

    write_spec("%x COMMENT\n%%\n<COMENT>a  skip")
    expect(check.last.map { |item| item.values_at("code", "help") }).to eq([["FLEXR-E010", "did you mean <COMMENT>?"]])
  end

  it "warns about return in actions" do
    invalid = ["a  { return :A }", "b  { return if text == 'b'; emit :B }", "c  {\n  emit :C\n  return\n}", "d  { if eof? then return end; emit :D }",
               "l  return :L", "<<EOF>>  { emit :E; return }"]
    valid = ["f  { check = lambda { return 1 }; emit :F, check.call }", "g  { emit :G, -> { return 1 }.call }", "h  { next if text == 'h'; emit :H }",
             "i  { emit :return }", "j  { emit :J, returned }", "k  { emit :K, 'a return' }", "m  { emit :M, { return: 1 } }",
             "n  { emit :N, \"it's; return 1; push :gone\" }", "o  { emit :O, '; return \"'; pop }"]
    File.binwrite(@path, @source = "%%\n#{(valid + invalid).join("\n")}\n%%\nclass ReturnLexer < Flexr::Lexer\nend\n")

    status, diagnostics = check
    warnings = diagnostics.select { |item| item.fetch("code") == "FLEXR-W030" }
    expect(status).to eq(0)
    expect(warnings.map { |item| item["location"] }).to eq(invalid.map { |rule| span(rule.start_with?("c") ? "c  {" : rule) })
    expect(diagnostics.map { |item| item.fetch("code") }).not_to include("FLEXR-W028")
    expect(check("--warn-as-error").first).to eq(1)
  end

  it "locates assignments to the variables of the runtime" do
    invalid = ['b  @buffer = +""; skip', "c  { @mine, @line = 1, 2; skip }", "<<EOF>>  { @pending ||= []; nil }"]
    File.binwrite(@path, @source = <<~SPEC)
      %%
      a  @mine = @state; emit :A
      @line=  emit :AT
      #{invalid.join("\n")}
      %%
      class Other
        def initialize = @line = 1
      end
      class VariableLexer < Flexr::Lexer
        @line = 1
        def self.make = @line = 1
        def reset = @steps += 1
      end
    SPEC

    status, diagnostics = check
    warnings = diagnostics.select { |item| item.fetch("code") == "FLEXR-W032" }
    expect(status).to eq(0)
    expect(warnings.map { |item| [item["message"][/@\w+/], item["location"]] })
      .to eq(%w[@buffer @line @pending].zip(invalid.map { |rule| span(rule) }) + [["@steps", span("@steps")]])
    expect(check("--warn-as-error").first).to eq(1)
  end

  it "locates comments that look like rules" do
    comments = ["#.*  skip", "#[^\\n\\]]*$  emit :NOTE"]
    others = ["# .*  skip", "#[a-z]+  emit :HASH", "#.*", "##", "#+  skip"]
    File.binwrite(@path, @source = "%%\r\na  emit :A\r\n#{[*others, *comments].join("\r\n")}\r\n\\#.*  skip\r\n%%\r\n#.*  skip\r\nclass NoteLexer < Flexr::Lexer\r\nend\r\n")

    status, diagnostics = check
    expect(status).to eq(0)
    expect(diagnostics.map { |item| item.values_at("code", "location") }).to eq(comments.map { |line| ["FLEXR-W033", span(line)] })
    expect(check("--warn-as-error").first).to eq(1)
  end

  it "locates actions that name a token without emit" do
    invalid = ["a  :A", "b  { :B }", "<<EOF>>  :E"]
    File.binwrite(@path, @source = "%%\nc  emit :C\nd  { emit :D, :d }\ne  { x = :E; emit x }\n#{invalid.join("\n")}\n%%\nclass BareLexer < Flexr::Lexer\nend\n")

    status, diagnostics = check
    expect(status).to eq(0)
    expect(diagnostics.map { |item| item.values_at("code", "help", "location") })
      .to eq(invalid.map { |rule| ["FLEXR-W031", "write emit :#{rule[-3..][/[A-E]/]} to return a token, or skip", span(rule)] })
  end

  it "reads a file with a byte order mark" do
    File.binwrite(@path, @source = "\uFEFF%token_kind struct\r\n%%\r\na  push :gone\r\n%%\r\nclass MarkLexer < Flexr::Lexer\r\nend\r\n")

    expect(check.last.map { |item| item.values_at("code", "location") }).to eq([["FLEXR-W028", span("a  push :gone")]])
    Flexr::Generator.new(@path, output: @output_path).generate
    expect(File.read(@output_path)).not_to include("\uFEFF")
  end

  it "locates the first byte that is not UTF-8" do
    File.binwrite(@path, "%%\r\na  skip\r\n# é caf\xE9 \xE8\r\n%%\r\nclass LatinLexer < Flexr::Lexer\r\nend\r\n".b)
    status, diagnostics = check
    first = File.binread(@path).index("\xE9 ".b)
    expect([status, diagnostics.map { |item| item.values_at("code", "message", "location") }])
      .to eq([1, [["FLEXR-E010", "the file is not valid UTF-8", [first, first + 1]]]])
  end

  it "says how to correct the syntax of other lexer generators" do
    footer = "class HelpLexer < Flexr::Lexer\nend\n"
    {
      "%{\nrequire 'set'\n%}\n%%\na skip\n%%\n#{footer}" => ["%{", "%{ is not supported", "write Ruby code after the second %% line, before the class"],
      "word [a-z]+\n%%\na skip\n%%\n#{footer}" =>
        ["word [a-z]+", "invalid definition name word", "start the name with an uppercase letter; write rules after the %% line"],
      "A a\nA b\n%%\na skip\n%%\n#{footer}" => ["A b", "duplicate definition A", nil],
      "%%\n/[a-z]+/ skip\n%%\n#{footer}" => ["/[a-z]+/ skip", "expected a pattern", "write the pattern without slashes, and a slash as \\/"],
      "%%\n// note\na skip\n%%\n#{footer}" => ["// note", "expected a pattern", "start a comment with #"],
      "%%\na skip\n#{footer}" => ["end", "expected a Ruby action after the pattern", "end the rules with a %% line before the Ruby code"],
      "%%\na\n%%\n#{footer}" => ["a", "expected a Ruby action after the pattern", nil]
    }.each do |source, (line, message, help)|
      File.binwrite(@path, source)
      status, diagnostics = check
      first = source.index(/^#{Regexp.escape(line)}$/)
      expect([status, diagnostics.map { |item| item.values_at("code", "message", "help", "location") }])
        .to eq([1, [["FLEXR-E010", message, help, [first, first + line.bytesize]]]])
    end
    File.binwrite(@path, "WORD [a-z]+\n%%\n# note\n{WORD} skip\n\\/ skip\n%%\n#{footer}")
    expect(check).to eq([0, []])
  end

  it "names states that nothing in the file enters" do
    declaration = "%x comment string heredoc tail"
    File.binwrite(@path, @source = "#{declaration}\n%%\nq  push :string\nh  { heredoc }\n<comment,string,heredoc,tail>.  skip\n" \
                                   "<<EOF>>  { begin_state(:tail); skip }\n%%\nclass UnenteredLexer < Flexr::Lexer\n" \
                                   "  def heredoc = push_state(:heredoc)\nend\n")

    _status, diagnostics = check("--warn", "all")
    infos = diagnostics.select { |item| item.fetch("code") == "FLEXR-I009" }
    expect(infos.map { |item| [item.fetch("message"), item["location"]] })
      .to eq([["nothing in this file enters state :comment", span(declaration)]])
    expect(check("--warn-as-error")).to eq([0, []])
  end

  it "locates Ruby syntax errors without running the code" do
    footer = "class SyntaxLexer < Flexr::Lexer\nend"
    {
      "%%\r\né  emit :E\r\n[a-z]+  { emit :W, [1 }\r\n%%\r\n#{footer}" => "[a-z]+  { emit :W, [1 }",
      "%x s\n%%\na  BEGIN(s);\n<s>b  pop\n%%\n#{footer}" => "a  BEGIN(s);",
      "%%\na  skip\n<<EOF>>  { emit :E,, 1 }\n%%\n#{footer}" => "<<EOF>>  { emit :E,, 1 }",
      "%%\na  skip\n%%\nraise 'ran'\nclass SyntaxLexer < Flexr::Lexer\n  def x = )\nend" => "def x = )"
    }.each do |source, line|
      File.binwrite(@path, @source = source)
      [[], ["--warn", "none"]].each do |options|
        status, diagnostics = check(*options)
        errors = diagnostics.select { |item| item.fetch("severity") == "error" }

        expect(status).to eq(1)
        expect(errors.map { |item| item.fetch("code") }).to eq(["FLEXR-E039"])
        expect(errors.first.fetch("message")).to start_with("invalid Ruby: ")
        expect(errors.first["location"]).to eq(span(line))
      end
    end
  end

  it "names the block pattern of rule files when a rule calls upto" do
    footer = "class SyntaxLexer < Flexr::Lexer\nend"
    helps = ['"/*" upto("*/") skip', "a  { emit :A, }"].map do |rule|
      File.binwrite(@path, @source = "%%\n#{rule}\n%%\n#{footer}")
      check.last.first["help"]
    end
    expect(helps).to eq(['upto(...) works only in the Ruby DSL; in a rule file write a block as \/\*(?~\*\/)\*\/', nil])
  end

  it "accepts valid Ruby without running it" do
    File.binwrite(@path, "%%\na  { X = text; emit :A, X }\n%%\nraise 'ran'\nclass SyntaxLexer < Flexr::Lexer\nend")

    expect(check).to eq([0, []])
  end

  it "locates settings and rules in the class body" do
    body = <<~RUBY
      class BodyLexer < Flexr::Lexer
        token_kind :struct
        rule(/1/, emit: :N)
        accel = 1
        accel :mine
        def self.accel(*) = nil
        def helper
          option :nested
        end
      end
      option :outside
    RUBY
    File.binwrite(@path, "%%\n[a-z]+  emit :WORD\n%%\n#{body}")

    _status, diagnostics = check
    warnings = diagnostics.select { |item| item.fetch("code") == "FLEXR-W029" }

    source = File.binread(@path)
    expect(warnings.map { |item| [source.byteslice(Range.new(*item["location"], true)), item.fetch("help")] }).to eq([
      ["token_kind", "write %token_kind before the first %% line"],
      ["rule", "write the rules between the two %% lines"]
    ])
  end

  it "explains why a setting in the class body fails to load" do
    File.binwrite(@path, "%%\n[a-z]+  emit :WORD\n%%\nclass BodyLexer < Flexr::Lexer\n  token_kind :struct\nend\n")
    source = Flexr::Generator.new(@path).generate

    expect { Module.new.module_eval(source) }.to raise_error(Flexr::FrozenSpecificationError, /%token_kind before the first %%/)
  end

  it "renders the empty state's declaration through the CLI" do
    write_spec("%x empty\n%%\na  skip")
    output = StringIO.new
    errors = StringIO.new

    status = Flexr::CLI.run(["check", @path, "--color", "never"], out: output, err: errors)

    expect(status).to eq(0)
    expect(errors.string).to be_empty
    expect(output.string).to include("warning[FLEXR-W002]", "  --> #{@path}:2:1\n",
                                     "2 | %x empty\n", "  | ^^^^^^^^\n")
  end

  it "preserves state locations when generation treats warnings as errors" do
    statement = "%x empty"
    write_spec("#{statement}\n%%\na  skip")

    expect { Flexr::Generator.new(@path, options: { warn_as_error: true }).generate }
      .to raise_error(Flexr::CompileError) do |error|
        expect(error.diagnostic.code).to eq("FLEXR-W002")
        expect(error.diagnostic.location).to eq(span(statement))
      end
  end

  %i[initial word].each do |state|
    it "locates the DFA limit error for the #{state} state in check and generation" do
      statement = "%x word"
      write_spec(state == :initial ? "%%\nab  skip" : "#{statement}\n%%\n<word>ab  skip")
      expected = span(state == :initial ? @class_source : statement)

      status, diagnostics = check("--max-dfa-states", "1")

      expect(status).to eq(1)
      expect(diagnostics.first).to include("code" => "FLEXR-E006", "location" => expected)
      expect(diagnostics.first.fetch("message")).to eq("DFA state limit exceeded while compiling rule /ab/")
      expect { Flexr::Generator.new(@path, options: { max_dfa_states: 1 }).generate }
        .to raise_error(Flexr::CompileError) do |error|
          expect(error.diagnostic.code).to eq("FLEXR-E006")
          expect(error.diagnostic.location).to eq(expected)
          expect(error.diagnostic.message).to eq("DFA state limit exceeded while compiling rule /ab/")
        end
    end
  end

  it "preserves rule locations when machine compilation fails within a state" do
    statement = "<word>(?>a|ab)c  skip"
    write_spec("%option allow_empty_match\n%x word\n%%\n#{statement}")

    status, diagnostics = check

    expect(status).to eq(1)
    expect(diagnostics.first).to include("code" => "FLEXR-E014", "location" => span(statement))
  end

  %i[initial word].each do |largest_state|
    it "locates the largest table at #{largest_state} and the total construction time at the lexer class" do
      class_location = [10, 100]
      state_location = [40, 80]
      states = {
        initial: Flexr::IR::State.new(name: :initial, inclusive: true, id: 0, location: class_location),
        word: Flexr::IR::State.new(name: :word, inclusive: false, id: 1, location: state_location)
      }
      spec = Flexr::IR::Spec.new(states: states, rules: [], options: {}, declared_tokens: [])
      compiled = Flexr::Automaton::CompiledSpec.new(
        machines: {}, stats: { initial: { states: 1, classes: 1 }, word: { states: 1, classes: 1 } }
      )
      compiled.stats[largest_state] = { states: 2_001, classes: 501 }

      diagnostics = Flexr::Automaton::Compiler.new(spec).send(:diagnostics_for, compiled, 0.501)

      expect(diagnostics.find { |item| item.code == "FLEXR-W011" }.location)
        .to eq(largest_state == :initial ? class_location : state_location)
      expect(diagnostics.find { |item| item.code == "FLEXR-W016" }.location).to eq(class_location)
    end
  end

  it "leaves state locations absent for the runtime DSL without source metadata" do
    lexer = Class.new(Flexr::Lexer) do
      state(:empty) { nil }
      rule(/ab/, skip: true)
    end

    expect(lexer.compile!.diagnostics.find { |item| item.code == "FLEXR-W002" }.location).to be_nil

    limited = Class.new(Flexr::Lexer) { rule(/ab/, skip: true) }
    limited.__flexr_config.options[:max_dfa_states] = 1
    expect { limited.compile! }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E006")
      expect(error.diagnostic.location).to be_nil
    end
  end
end
