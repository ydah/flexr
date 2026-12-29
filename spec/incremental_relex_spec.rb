# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "incremental lexing" do
  def edit(start_byte, end_byte, replacement)
    Flexr::Runtime::Edit.new(start_byte: start_byte, end_byte: end_byte, replacement: replacement)
  end

  def located(tokens)
    tokens.map { |token| [token.type, token.value, token.location.to_h, token.channel, located(token.leading_trivia)] }
  end

  it "reuses the unaffected prefix and converged suffix of a same-length edit" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule(" ", skip: true)
    end

    original = lexer.incremental("alpha beta gamma delta")
    revised = original.relex(edit(6, 10, "zedx"))

    expect(revised.input).to eq("alpha zedx gamma delta")
    expect(revised.tokens).to eq(lexer.new(revised.input).tokens)
    expect(revised.tokens.first).to equal(original.tokens.first)
    expect(revised.tokens[2]).to equal(original.tokens[2])
    expect(revised.tokens.last).to equal(original.tokens.last)
    expect(original.tokens[1]).to eq([:WORD, "beta"])
  end

  it "retains exact located tokens across width and line changes" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      rule(/[ \n]+/, skip: true)
    end
    current = Flexr::Runtime::PositionedIncremental.new(lexer, "a bb ccc\nd eee\nf")
    original = current.tokens
    [[0, 1, "zzzz"], [5, 5, "x\n"], [0, 4, "q"], [5, 6, "a"]].each do |first, last, replacement|
      current = current.relex(Flexr::Runtime::Edit.new(start_byte: first, end_byte: last, replacement: replacement))
      expect(current.tokens.to_a).to eq(Flexr::Runtime::PositionedIncremental.new(lexer, current.input).tokens.to_a)
      expect(current.tokens).to be_frozen
    end
    expect(original.map(&:value)).to eq(%w[a bb ccc d eee f])
  end

  it "handles a located restart with no compatible boundary at the old EOF" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/"[^"]*"/, emit: :STRING)
      rule(/[\r\n]+/, skip: true)
    end
    snapshot = Flexr::Runtime::PositionedIncremental.new(lexer, "\r\"\"\n")
    edited = snapshot.relex(Flexr::Runtime::Edit.new(start_byte: 0, end_byte: 3, replacement: ""))

    expect(edited.input).to eq("\n")
    expect(edited.tokens).to be_empty
  end

  it "restarts before tokens whose longest match depended on the previous EOF" do
    lexer = Class.new(Flexr::Lexer) do
      rule("a", emit: :ATOM)
      rule(/a+z/, emit: :LONG)
    end

    original = lexer.incremental("aaaa")
    revised = original.relex(edit(4, 4, "z"))

    expect(original.tokens).to eq(Array.new(4) { [:ATOM, "a"] })
    expect(revised.tokens).to eq([[:LONG, "aaaaz"]])
  end

  it "relocates structured tokens and trivia across consecutive edits" do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/[a-zé]+/, emit: :WORD)
      rule(/[ \n]+/, channel: :whitespace)
      rule(/#[^\n]*/, channel: :comment)
    end

    original = lexer.incremental("head # note\né xx zz\nlast", filename: "edit.txt")
    revised = original.relex(edit(0, 4, "a\nlonger"))
    expected = lexer.new(revised.input, filename: "edit.txt").tokens

    expect(located(revised.tokens)).to eq(located(expected))
    suffix = revised.tokens.find { |token| token.value == "é" }
    expect(suffix.location).to have_attributes(line_begin: 3, column_begin: 1)
    expect(suffix.leading_trivia.first.location).to have_attributes(line_begin: 2, column_begin: 7)

    second_start = revised.input.b.index("xx")
    completed = revised.relex(edit(second_start, second_start + 2, "m\néé"))
    expect(located(completed.tokens)).to eq(located(lexer.new(completed.input, filename: "edit.txt").tokens))
    expect(original.input).to eq("head # note\né xx zz\nlast")
  end

  it "preserves synthetic layout tokens when an edit shifts their positions" do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      indentation newline: :NL, indent: :IN, dedent: :OUT
      rule("\n", emit: :NL)
      rule(/ +/, skip: true)
      rule(/[a-z]+/, emit: :WORD)
    end

    original = lexer.incremental("root\n  child\n    deep\n  peer\nend")
    revised = original.relex(edit(7, 12, "kid\n  next"))

    expect(revised.tokens.map(&:type)).to eq(%i[WORD NL IN WORD NL WORD NL IN WORD NL OUT WORD NL OUT WORD])
    expect(located(revised.tokens)).to eq(located(lexer.new(revised.input).tokens))
  end

  it "restarts before an earlier failed lookahead when a later insertion makes it succeed" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/a(?=b+z)/, emit: :WITH_TAIL)
      rule("a", emit: :A)
      rule(/b+/, emit: :BS)
      rule("z", emit: :Z)
    end

    original = lexer.incremental("abbb")
    revised = original.relex(edit(4, 4, "z"))

    expect(original.tokens).to eq([[:A, "a"], [:BS, "bbb"]])
    expect(revised.tokens).to eq([[:WITH_TAIL, "a"], [:BS, "bbb"], [:Z, "z"]])
  end

  it "tracks a longer lookahead when reusing a same-length edit's suffix" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/a(?=b+z)/, emit: :WITH_TAIL)
      rule(/[ax]/, emit: :HEAD)
      rule("b", emit: :B)
      rule(/[qz]/, emit: :TAIL)
    end

    original = lexer.incremental("xbbbbq")
    revised = original.relex(edit(0, 1, "a"))
    completed = revised.relex(edit(5, 6, "z"))

    expect(revised.tokens.first).to eq([:HEAD, "a"])
    expect(revised.tokens[1]).to equal(original.tokens[1])
    expect(completed.tokens.first).to eq([:WITH_TAIL, "a"])
    expect(completed.tokens).to eq(lexer.new(completed.input).tokens)
  end

  it "compares trailing lookbehind context before reusing an unchanged suffix" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[ab]/, emit: :HEAD)
      rule("x", emit: :X)
      rule(" ", skip: true)
      rule("q", followed_by: /(?<=ax q)y/, emit: :WITH_CONTEXT)
      rule("q", emit: :Q)
      rule("y", emit: :Y)
    end

    original = lexer.incremental("ax qy")
    revised = original.relex(edit(0, 1, "b"))

    expect(original.tokens.map(&:first)).to eq(%i[HEAD X WITH_CONTEXT Y])
    expect(revised.tokens).to eq([[:HEAD, "b"], [:X, "x"], [:Q, "q"], [:Y, "y"]])
  end

  it "gives UTF-8 text for UTF-8 input that is marked as US-ASCII" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z日]+/, emit: :WORD)
      rule(/ /, skip: true)
    end
    input = "ab 日c".dup.force_encoding(Encoding::US_ASCII)
    expected = [[:WORD, "ab"], [:WORD, "日c"]]

    expect(lexer.new(input).tokens).to eq(expected)
    expect(lexer.new(input.dup.freeze).tokens).to eq(expected)
    expect(lexer.parallel_tokens(input, min_bytes: 0)).to eq(expected)
    expect(lexer.incremental(input).tokens).to eq(expected)
    expect(lexer.new(input, freeze_input: false).input).to equal(input)
    expect(input.encoding).to eq(Encoding::US_ASCII)
  end

  it "reads an ASCII document as UTF-8 so that an edit can insert other characters" do
    lexer = Class.new(Flexr::Lexer) { rule(/[a-z日]+/, emit: :WORD) }
    document = lexer.incremental("ab".encode(Encoding::US_ASCII))
    updated = document.relex(Flexr::Runtime::Edit.new(start_byte: 1, end_byte: 1, replacement: "日"))

    expect(updated.input).to eq("a日b")
    expect(updated.tokens).to eq([[:WORD, "a日b"]])
    expect(document.input).to eq("ab")
  end

  it "waits for the whole lexical state stack to converge when actions are pure" do
    lexer = Class.new(Flexr::Lexer) do
      rule("<") do
        push(:left)
        emit(:OPEN)
      end
      rule(">") do
        push(:right)
        emit(:OPEN)
      end
      rule("z", emit: :Z)

      state :left, :right do
        rule("[") do
          push(:inner)
          emit(:ENTER)
        end
        rule("!") do
          pop
          emit(:EXIT)
        end
      end
      state(:left) { rule("x", emit: :LEFT) }
      state(:right) { rule("x", emit: :RIGHT) }
      state :inner do
        rule("]") do
          pop
          emit(:LEAVE)
        end
      end
    end

    original = lexer.incremental("<[]x!zz", pure_actions: true)
    revised = original.relex(edit(0, 1, ">"))

    expect(original.tokens.map(&:first)).to eq(%i[OPEN ENTER LEAVE LEFT EXIT Z Z])
    expect(revised.tokens.map(&:first)).to eq(%i[OPEN ENTER LEAVE RIGHT EXIT Z Z])
    expect(revised.tokens.last).to equal(original.tokens.last)
  end

  %i[array struct].each do |kind|
    it "restores line starts, preceding text, states, and previous tokens for #{kind} tokens" do
      lexer = Class.new(Flexr::Lexer) do
        token_kind kind
        rule(/^#[a-z]*/, emit: :HEAD)
        rule(/(?<=a)b/, emit: :AFTER_A)
        rule(/a\b/, emit: :END_A)
        rule(/[a-z]+$/, emit: :LAST)
        rule("a", followed_by: /b*c/, emit: :AHEAD)
        rule("/", after_token: %i[AFTER_A LAST LETTER], emit: :DIV)
        rule(%r{/[^/\n]*/}, not_after_token: %i[AFTER_A LAST LETTER], emit: :REGEXP)
        rule("(") do
          push :inner
          emit :OPEN
        end
        rule(/[a-z]/, emit: :LETTER)
        rule(/é+/, emit: :WIDE)
        rule(/[ \n]/, skip: true)
        state(:inner) do
          rule(")") do
            pop
            emit :CLOSE
          end
          rule("(") do
            push :inner
            emit :OPEN
          end
          rule(/^b/, emit: :INNER_START)
          rule(/[^()]/, emit: :INNER)
        end
      end
      random = Random.new(1)
      text = ->(size) { Array.new(random.rand(size)) { %W[a b c # / ( ) \n é ab abc].sample(random: random) }.join }

      150.times do
        current = lexer.incremental(text.call(14), pure_actions: true, error_mode: :token)
        6.times do
          input = current.input
          first, last = Array.new(2) { input[0, random.rand(input.length + 1)].bytesize }.sort
          current = current.relex(edit(first, last, text.call(3)))
          expect(current.tokens.to_a).to eq(lexer.new(current.input, error_mode: :token).tokens), [input, first, last, current.input].inspect
        end
      end
    end
  end

  it "runs arbitrary rule actions for the entire revised document" do
    calls = []
    lexer = Class.new(Flexr::Lexer) do
      rule(" ", skip: true)
      rule(/[a-z]/) do
        calls << text
        emit(:LETTER, calls.length)
      end
    end

    original = lexer.incremental("a b c")
    revised = original.relex(edit(2, 3, "x"))

    expect(calls).to eq(%w[a b c a x c])
    expect(original.tokens).to eq([[:LETTER, 1], [:LETTER, 2], [:LETTER, 3]])
    expect(revised.tokens).to eq([[:LETTER, 4], [:LETTER, 5], [:LETTER, 6]])
  end

  it "relexes incomplete editor input under the requested recovery policy" do
    lexer = Class.new(Flexr::Lexer) do
      rule(" ", skip: true)
      rule(/[a-z]/, emit: :LETTER)
    end

    original = lexer.incremental("a ? c", error_mode: :token)
    revised = original.relex(edit(2, 3, "b"))

    expect(original.tokens).to eq([[:LETTER, "a"], [:error, "?"], [:LETTER, "c"]])
    expect(revised.tokens).to eq([[:LETTER, "a"], [:LETTER, "b"], [:LETTER, "c"]])
  end

  it "validates half-open byte ranges and keeps prior input snapshots intact" do
    lexer = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/./, emit: :CHARACTER)
    end
    input = +"éx"
    filename = +"editor.txt"
    original = lexer.incremental(input, filename: filename)
    input.replace("abc")
    filename.replace("other.txt")

    aggregate_failures do
      [[-1, 0], [2, 1], [0, 4], [0, 1], [1, 2]].each do |start_byte, end_byte|
        expect { original.relex(edit(start_byte, end_byte, "a")) }.to raise_error(ArgumentError)
      end
    end

    replacement = +"b"
    revised = original.relex(edit(0, 2, replacement))
    replacement.replace("c")

    expect(original.input).to eq("éx")
    expect(original.tokens.map(&:value)).to eq(%w[é x])
    expect(revised.input).to eq("bx")
    expect(revised.tokens.map(&:value)).to eq(%w[b x])
    expect(revised.tokens.map { |token| token.location.filename }).to eq(%w[editor.txt editor.txt])
  end

  [[:table, false], [:direct, true]].each do |backend, standalone|
    it "matches whole-input scanning and reuses its suffix in generated #{backend} mode with standalone=#{standalone}" do
      source = <<~RUBY
        %%
        " "  skip
        [a-z]+  emit :WORD
        %%
        class IncrementalParityLexer < Flexr::Lexer
        end
      RUBY
      runner = <<~RUBY
        load ARGV.fetch(0)
        before = IncrementalParityLexer.incremental("begin middle ending")
        edit = Flexr::Runtime::Edit.new(start_byte: 6, end_byte: 12, replacement: "center")
        after = before.relex(edit)
        abort "tokens differ from a full scan" unless after.tokens == IncrementalParityLexer.new(after.input).tokens
        abort "suffix was rescanned" unless after.tokens.last.equal?(before.tokens.last)
      RUBY

      Dir.mktmpdir("flexr-incremental-") do |directory|
        specification = File.join(directory, "incremental.flexr")
        artifact = File.join(directory, "incremental.rb")
        File.binwrite(specification, source)
        Flexr::Generator.new(specification, output: artifact, options: {backend: backend, standalone: standalone}).generate
        command = [RbConfig.ruby, *(standalone ? ["--disable-gems"] : %w[-Ilib -rflexr])]
        environment = standalone ? {"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil} : {}
        _output, error, status = Open3.capture3(environment, *command, "-e", runner, artifact)

        expect(status).to be_success, error
      end
    end
  end
end
