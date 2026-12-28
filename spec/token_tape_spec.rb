# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe Flexr::Lexer, ".tape" do
  it "preserves declaration order, byte ranges, snapshots and UTF-8 locations" do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      emits :NEWLINE, :WORD
      rule("éa", emit: :WORD)
      rule("測", emit: :WORD)
      rule("\n", emit: :NEWLINE)
      rule(/ +/, skip: true)
    end
    source = +"éa\n 測"
    expected = lexer.new(source, filename: "tape.txt").tokens

    tape = lexer.tape(source, filename: "tape.txt")
    source.replace("changed")

    expect(lexer.token_types).to eq(%i[NEWLINE WORD])
    expect(tape).to be_frozen
    expect(tape.size).to eq(3)
    expect(tape.each.to_a).to eq([[1, 0, 3], [0, 3, 4], [1, 5, 8]])
    expect(tape.type(2)).to eq(:WORD)
    expect(tape.text(2)).to eq("測")
    expect(tape.value(2)).to eq("測")
    expect(tape.location(2).to_h).to eq(expected[2].location.to_h)
    expect(tape.to_tokens).to eq(expected)
  end

  it "preserves captured action values, special tokens and channel trivia" do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      backend :firstmatch
      rule(/ +/, emit: :SPACE, channel: :trivia)
      rule(/(?<digits>\d+)/, emits: :NUMBER) { emit :NUMBER, captures[:digits].to_i }
      on_eof { emit :END, nil }
    end

    %i[default all].each do |channels|
      tape = lexer.tape(" 12 ", channels: channels)
      tokens = lexer.new(" 12 ").tokens(channels: channels)
      expect(tape.to_tokens).to eq(tokens)
      expect(tape.size).to eq(tokens.size)
      tokens.each_with_index do |token, index|
        expect(tape.channel(index)).to eq(token.channel)
        expect(tape.location(index)).to eq(token.location)
        expect(tape.to_tokens[index].leading_trivia).to eq(token.leading_trivia)
      end
      number = channels == :all ? 1 : 0
      expect(tape.text(number)).to eq("12")
      expect(tape.value(number)).to eq(12)
      expect(tape.value(tape.size - 1)).to be_nil
    end
  end

  it "preserves nested source text independently of filename and custom values" do
    lexer = Class.new(Flexr::Lexer) do
      option :input_stack
      rule("@", skip: true) { raise "skip wins" }
      rule("!") do
        push_input("é")
        skip
      end
      rule("é") { emit :VALUE, 7 }
      rule("a", emit: :A)
    end
    tape = lexer.tape("!a")

    expect(tape.to_tokens).to eq(lexer.new("!a").tokens)
    expect(tape.each.to_a).to eq([[1, 0, 2], [0, 1, 2]])
    expect(tape.text(0)).to eq("é")
    expect(tape.text(1)).to eq("a")
  end

  it "retains zero-width array indentation tokens" do
    lexer = Class.new(Flexr::Lexer) do
      indentation newline: :NEWLINE, indent: :INDENT, dedent: :DEDENT
      rule("\n", emit: :NEWLINE)
      rule(/ +/, skip: true)
      rule("a", emit: :WORD)
    end

    tape = lexer.tape("a\n a")
    expect(tape.to_tokens).to eq(lexer.new("a\n a").tokens)
    expect(tape.each.to_a.select { |_, first, last| first == last }.map { |id, first, _| [tape.token_types[id], first] })
      .to eq([[:INDENT, 3], [:DEDENT, 4]])
  end

  it "rebases nested array delegation to the parent source" do
    leaf = Class.new(Flexr::Lexer) { rule(/[a-z]/) { emit :LETTER, text.ord } }
    child = Class.new(Flexr::Lexer) do
      rule(/\{(?<code>[a-z]+)\}/) { delegate leaf, capture: :code }
    end
    parent = Class.new(Flexr::Lexer) do
      rule(/\[(?<code>\{[a-z]+\})\]/) { delegate child, capture: :code }
    end
    source = "[{ab}]"
    tape = parent.tape(source)

    expect(tape.to_tokens).to eq(parent.new(source).tokens)
    expect([tape.text(0), tape.text(1)]).to eq(%w[a b])
    expect(tape.location(0)).to have_attributes(byte_begin: 2, byte_end: 3, column_begin: 3)
    expect(tape.location(1)).to have_attributes(byte_begin: 3, byte_end: 4, column_begin: 4)
  end

  it "equals the tokens or the error of a full scan in each kind of lexer" do
    rules = proc do
      rule("a", emit: :A)
      rule("é", emit: :E)
      rule("測", emit: :KANJI)
      rule(/[ \n]+/, skip: true)
    end
    lexers = {
      plain: proc {}, binary: proc { encoding :binary }, eof: proc { on_eof { emit :END } }, channel: proc { rule("#", emit: :NOTE, channel: :note) },
      action: proc { rule("!") { emit :CODE, 33 } }, filter: proc { rule("#", emit: :AFTER, after_token: :A) },
      keywords: proc do
        rule(/[x-z]+/, emit: :WORD)
        keywords({ "xy" => :KEY }, among: :WORD)
      end,
      layout: proc { indentation newline: :NEWLINE, indent: :INDENT, dedent: :DEDENT }
    }
    result = lambda do |&scan|
      scan.call
    rescue Flexr::LexError => e
      [e.message, e.byte_pos, e.line, e.filename]
    end
    inputs = ["", "a", "a\n a a\n", "aé 測\n\n é測a", "a\né測 é?", "é\n\n?", "?", "a#a\n#", "xy a#\n xyz", "a!a", "a\né\xffa", "\xe9a"]
    lexers.each do |name, extra|
      %i[array struct].each do |kind|
        lexer = Class.new(Flexr::Lexer) do
          token_kind kind
          instance_exec(&extra)
          instance_exec(&rules) unless name == :binary
          [["a", :A], ["\xe9".b, :HIGH]].each { |text, type| rule(text, emit: type) } if name == :binary
          rule(/[ \n]+/, skip: true) if name == :binary
        end
        inputs.product(%i[default all]).each do |input, channels|
          expected = result.call { lexer.new(input.dup, filename: "in.txt").tokens(channels: channels) }
          actual = result.call { lexer.tape(input.dup, filename: "in.txt", channels: channels).to_tokens }
          expect([name, kind, input, channels, actual]).to eq([name, kind, input, channels, expected])
        end
      end
    end
  end

  it "calls the methods that a lexer overrides" do
    lexer = Class.new(Flexr::Lexer) do
      rule("a", emit: :A)
      define_method(:emit) { |type, value = text| super(type, value.upcase) }
    end
    expect(lexer.new("aa").tokens).to eq([[:A, "A"], [:A, "A"]])
    expect(lexer.tape("aa").to_tokens).to eq([[:A, "A"], [:A, "A"]])
  end

  it "locates tokens of pushed inputs and indentation like struct tokens" do
    define = lambda do |kind, &body|
      Class.new(Flexr::Lexer) do
        token_kind kind
        class_exec(&body)
      end
    end
    pushed = proc do
      option :input_stack
      rule("!") do
        push_input("\n\né", filename: "pushed.txt")
        skip
      end
      rule(/[aé]/, emit: :LETTER)
      rule("\n", skip: true)
    end
    indented = proc do
      indentation newline: :NEWLINE, indent: :INDENT, dedent: :DEDENT
      rule("\n", emit: :NEWLINE)
      rule(/ +/, skip: true)
      rule(/[aé]/, emit: :LETTER)
    end
    [[pushed, "a\na!a"], [indented, "é\n  a\n  a\né\n a"]].each do |body, input|
      tokens = define.call(:struct, &body).new(input, filename: "in.txt").tokens
      tape = define.call(:array, &body).tape(input, filename: "in.txt")
      expect(Array.new(tape.size) { |index| [tape.type(index), tape.location(index).to_h] })
        .to eq(tokens.map { |token| [token.type, token.location.to_h] })
    end
  end

  it "keeps tokens of strings that change their own methods" do
    lexer = Class.new(Flexr::Lexer) { rule("a", emit: :A) }
    expect(lexer.tape(Class.new(String).new("aa")).to_tokens).to eq([[:A, "a"], [:A, "a"]])
  end

  it "declares the types of an indentation layout" do
    lexer = Class.new(Flexr::Lexer) do
      indentation newline: :NEWLINE, indent: :INDENT, dedent: :DEDENT
      rule("a", emit: :WORD)
    end
    expect(lexer.token_types).to eq(%i[WORD NEWLINE INDENT DEDENT])
  end

  it "copies the filename and rejects indexes and options that it does not know" do
    lexer = Class.new(Flexr::Lexer) { rule(/[ab]/, emit: :A) }
    filename = +"in.txt"
    tape = lexer.tape("ab", filename: filename)
    filename << ".changed"

    expect(tape.location(1)).to have_attributes(filename: "in.txt", byte_begin: 1, byte_end: 2, line_begin: 1, column_begin: 2, column_end: 3)
    expect(tape.each).to have_attributes(size: 2)
    expect(tape.each { nil }).to equal(tape)
    [-1, 2, 1.0, nil].each do |index|
      expect { tape.text(index) }.to raise_error(IndexError, "token index #{index} is outside the tape")
      expect { tape.channel(index) }.to raise_error(IndexError)
    end
    expect { lexer.tape("a", channels: :note) }.to raise_error(ArgumentError, "channels must be :default or :all")
    expect { lexer.tape(Flexr::Runtime::Push::Source.allocate) }.to raise_error(ArgumentError, "push input cannot produce a token tape")
  end

  it "keeps the channel of the rule that reject! selects" do
    lexer = Class.new(Flexr::Lexer) do
      option :reject
      rule(/ab/, channel: :note) { reject! }
      rule(/a/) { emit :A }
      rule(/b/, channel: :tail) { emit :B }
    end
    tokens = lexer.new("ab").tokens(channels: :all)
    tape = lexer.tape("ab", channels: :all)
    expect(tape.to_tokens).to eq(tokens)
    expect([tape.channel(0), tape.channel(1)]).to eq(%i[default tail])
  end

  it "allocates at most 0.1 objects per token on a warmed declarative lexer" do
    skip "allocation counts require CRuby" unless RUBY_ENGINE == "ruby"

    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/ +/, skip: true)
      rule(/[a-z]+/, emit: :WORD)
      rule("\n", emit: :NEWLINE)
    end
    source = ("name other\n" * 5_000).freeze
    expected = lexer.new(source).tokens
    2.times { lexer.tape(source) }

    before = GC.stat(:total_allocated_objects)
    tape = lexer.tape(source)
    allocated = GC.stat(:total_allocated_objects) - before

    expect(tape.size).to eq(expected.size)
    expect(allocated.fdiv(tape.size)).to be <= 0.1
    expect(tape.to_tokens).to eq(expected)
  end

  it "uses the embedded implementation in standalone artifacts" do
    Dir.mktmpdir("flexr-tape-") do |directory|
      specification = File.join(directory, "tape.flexr")
      artifact = File.join(directory, "tape.rb")
      File.write(specification, <<~'LEXER')
        %token_kind struct
        %%
        "é"  emit :WORD
        "\n"  skip
        %%
        class TapeStandaloneLexer < Flexr::Lexer
        end
      LEXER
      Flexr::Generator.new(specification, output: artifact, options: {standalone: true}).generate
      runner = <<~'RUNNER'
        load ARGV.fetch(0)
        source = ("é\n" * 2_000).freeze
        expected = TapeStandaloneLexer.new(source).tokens
        2.times { TapeStandaloneLexer.tape(source) }
        before = GC.stat(:total_allocated_objects) if RUBY_ENGINE == "ruby"
        tape = TapeStandaloneLexer.tape(source)
        if before && (GC.stat(:total_allocated_objects) - before).fdiv(tape.size) > 0.1
          abort "standalone tape allocated per token"
        end
        abort "token tape differs" unless tape.to_tokens == expected

        if defined?(Ractor)
          Flexr::Generated.shareable!(TapeStandaloneLexer)
          worker = Ractor.new(source) do |input|
            TapeStandaloneLexer.tape(input).location(1).to_h
          end
          location = worker.respond_to?(:value) ? worker.value : worker.take
          abort "standalone tape location differs in a Ractor" unless location == expected[1].location.to_h
        end
      RUNNER
      _output, error, status = Open3.capture3({"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil}, RbConfig.ruby, "--disable-gems",
                                            "-e", runner, artifact)
      expect(status).to be_success, error
    end
  end
end
