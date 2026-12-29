# frozen_string_literal: true

class RuntimeChunkedInput
  attr_reader :reads

  def initialize(value)
    @value = value.dup
    @reads = []
  end

  def read(size)
    @reads << size
    return nil if @value.empty?

    chunk = @value.byteslice(0, [size, @value.bytesize].min)
    @value = @value.byteslice(chunk.bytesize..).to_s
    chunk
  end
end

RSpec.describe "Flexr runtime" do
  it "accepts a literal followed_by context" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/a/, followed_by: "b") { emit :A }
      rule(/./) { emit :OTHER }
    end

    expect(lexer_class.new("ab").tokens).to eq([[:A, "a"], [:OTHER, "b"]])
  end

  it "keeps Unicode reference matching local to reference alternatives" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(["1", /\p{L}/]) { emit :MIXED }
      rule(/./) { emit :OTHER }
    end

    expect(lexer_class.new("1a").tokens).to eq([[:MIXED, "1"], [:MIXED, "a"]])
  end

  it "uses the vendored UCD reference path for Unicode shorthands" do
    lexer_class = Class.new(Flexr::Lexer) do
      option :unicode
      rule(/\w+/) { emit :WORD }
      rule(/./) { emit :OTHER }
    end

    expect(lexer_class.new("abc١!").tokens).to eq([[:WORD, "abc١"], [:OTHER, "!"]])
  end

  it "uses the vendored UCD for Unicode trailing context" do
    newly_assigned = [0x18db8].pack("U")
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/a/, followed_by: /\p{L}/) { emit :A }
      rule(/./) { emit :OTHER }
    end

    expect(lexer_class.new("a#{newly_assigned}").tokens)
      .to eq([[:A, "a"], [:OTHER, newly_assigned]])
  end

  it "uses the vendored UCD in the firstmatch backend" do
    newly_assigned = [0x18db8].pack("U")
    lexer_class = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/\p{L}/) { emit :LETTER }
      rule(/./) { emit :OTHER }
    end

    expect(lexer_class.new(newly_assigned).tokens).to eq([[:LETTER, newly_assigned]])
  end

  it "reports UTF-8 columns in characters" do
    lexer_class = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/./) { emit :CHAR }
    end

    locations = lexer_class.new("あa").tokens.map(&:location)
    expect(locations.map { |location| [location.column_begin, location.column_end] })
      .to eq([[1, 2], [2, 3]])
  end

  it "updates line state without changing newline semantics" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/\n/) { emit :NEWLINE, lineno }
      rule(/./) { emit :CHAR, lineno }
    end

    expect(lexer_class.new("a\nb").tokens).to eq([
      [:CHAR, 1], [:NEWLINE, 1], [:CHAR, 2]
    ])
  end

  it "joins matches after more into the next token text" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/"/) do
        push :quoted
        more
        skip
      end

      state :quoted do
        rule(/[^"\\]+/) do
          more
          skip
        end
        rule(/"/) do
          emit :STRING, text
          pop
        end
      end
    end

    expect(lexer_class.new('"hello"').tokens).to eq([[:STRING, '"hello"']])
  end

  it "refills IO input without reading it all during initialization" do
    input = RuntimeChunkedInput.new("abcdef")
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/) { emit :WORD, text }
    end

    lexer = lexer_class.new(input, chunk_size: 1)
    expect(input.reads).to be_empty
    expect(lexer.tokens).to eq([[:WORD, "abcdef"]])
    expect(input.reads.length).to be > 1
    expect(input.reads).to all(eq(1))
  end

  it "preserves UTF-8 encoding while refilling one byte at a time" do
    input = RuntimeChunkedInput.new("あいう")
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/\p{Hiragana}+/) { emit :WORD, text }
    end

    lexer = lexer_class.new(input, chunk_size: 1)
    expect(lexer.tokens).to eq([[:WORD, "あいう"]])
    expect(lexer.input.encoding).to eq(Encoding::UTF_8)
    expect(lexer.input.valid_encoding?).to be(true)
  end

  it "gives IO input the lexer encoding although IO#read returns binary chunks" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/./) { text.length == 1 ? emit(:CHAR, text) : emit(:BYTES, text) }
    end
    binary_class = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      rule(/./n) { emit :BYTE, text }
    end

    [1, 2, 64].each do |chunk_size|
      tokens = lexer_class.new(StringIO.new("aé"), chunk_size: chunk_size).tokens
      expect(tokens).to eq([[:CHAR, "a"], [:CHAR, "é"]])
      expect(tokens.map { |_, text| text.encoding }).to all(eq(Encoding::UTF_8))
      expect(binary_class.new(StringIO.new("é"), chunk_size: chunk_size).tokens).to eq([[:BYTE, "\xC3".b], [:BYTE, "\xA9".b]])
    end
  end

  it "does not drain an IO for a short reference match" do
    input = RuntimeChunkedInput.new("a" * 100_000)
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/\p{L}/) { emit :LETTER }
    end

    expect(lexer_class.new(input, chunk_size: 1).next_token).to eq([:LETTER, "a"])
    expect(input.reads.length).to be < 10
  end

  it "does not drain an IO for a short firstmatch match" do
    input = RuntimeChunkedInput.new("a" * 100_000)
    lexer_class = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a/) { emit :LETTER }
    end

    expect(lexer_class.new(input, chunk_size: 1).next_token).to eq([:LETTER, "a"])
    expect(input.reads.length).to be < 10
  end

  it "keeps firstmatch semantics across chunk boundaries" do
    input = RuntimeChunkedInput.new("aaab")
    lexer_class = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a{2,4}b/) { emit :AB }
      rule(/./) { emit :CHAR }
    end

    expect(lexer_class.new(input, chunk_size: 1).tokens).to eq([[:AB, "aaab"]])
  end

  it "enforces max_token_size for reference matches" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/\p{Hiragana}+/) { emit :WORD, text }
    end

    expect { lexer_class.new("あいう", max_token_size: 2).tokens }
      .to raise_error(Flexr::Runtime::TokenTooLargeError)
  end

  it "labels max_token_size failures with FLEXR-E012" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/a+/) { emit :WORD }
    end

    error = begin
      lexer_class.new("aaaa", filename: "input.txt", max_token_size: 2).tokens
    rescue Flexr::Runtime::TokenTooLargeError => e
      e
    end

    expect(error.code).to eq("FLEXR-E012")
    expect(error.diagnostic.code).to eq("FLEXR-E012")
    expect(error.diagnostic.help).to include("max_token_size")
    expect(error.message).to eq("token exceeds max_token_size")
    expect([error.filename, error.byte_pos, error.line, error.rule]).to eq(["input.txt", 0, 1, 0])
  end

  it "enforces max_token_size in the firstmatch backend" do
    lexer_class = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a+/) { emit :WORD, text }
    end

    expect { lexer_class.new("aaaa", max_token_size: 3).tokens }
      .to raise_error(Flexr::Runtime::TokenTooLargeError)
  end

  it "raises when a token exceeds max_token_size, including a more prefix" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/"/) do
        more
        skip
      end
      rule(/[a-z]+/) do
        more
        skip
      end
      rule(/!/) do
        emit :TEXT, text
      end
    end

    expect { lexer_class.new('"abcd!', max_token_size: 4).tokens }
      .to raise_error(Flexr::Runtime::TokenTooLargeError)
  end

  it "protects the state stack with a configurable limit" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/a/) do
        push :nested
        push :nested
      end
      state :nested do
        rule(/b/) { skip }
      end
    end

    expect { lexer_class.new("a", max_state_stack: 1).tokens }
      .to raise_error(Flexr::Runtime::StateStackOverflowError)
  end

  it "restarts EOF processing after an EOF action changes state" do
    lexer_class = Class.new(Flexr::Lexer) do
      on_eof { begin_state :finished }

      state :finished do
        on_eof { emit :EOF, :finished }
      end
    end

    lexer = lexer_class.new("")
    expect(lexer.tokens).to eq([%i[EOF finished]])
    expect(lexer.next_token).to be_nil
  end

  it "runs an EOF action in every state of the enclosing blocks" do
    rules = proc do
      rule(/s/) { begin_state :single }
      rule(/d/) { begin_state :double }
    end
    named = Class.new(Flexr::Lexer) do
      class_eval(&rules)
      state(:single, :double) { on_eof { emit :EOF, @state } }
    end
    all = Class.new(Flexr::Lexer) do
      class_eval(&rules)
      state(:single, :double) { rule(/x/, skip: true) }
      all_states { on_eof { emit :EOF, @state } }
    end

    expect(["", "s", "d"].map { |input| named.new(input).tokens }).to eq([[], [%i[EOF single]], [%i[EOF double]]])
    expect(["", "s", "d"].map { |input| all.new(input).tokens }).to eq([[%i[EOF initial]], [%i[EOF single]], [%i[EOF double]]])
  end

  it "turns invalid UTF-8 bytes into ordinary unmatched-byte errors" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/./) { emit :CHAR }
    end
    input = "\xff".b.force_encoding(Encoding::UTF_8).freeze

    expect(lexer_class.new(input, error_mode: :token).tokens).to eq([[:error, input]])
  end

  it "continues after unmatched bytes in panic mode" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/) { emit :WORD }
    end

    expect(lexer_class.new("!ok", error_mode: :panic).tokens).to eq([[:WORD, "ok"]])
  end

  it "accepts a token exactly at max_token_size" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/a+/) { emit :WORD, text }
    end

    expect(lexer_class.new("aaaa", max_token_size: 4).tokens).to eq([[:WORD, "aaaa"]])
  end

  it "keeps early token limits active when the caller retains mutable input" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/a+/) { emit :A }
    end
    input = +"a"
    lexer = lexer_class.new(input, max_token_size: 1, freeze_input: false)
    input << "a"

    expect { lexer.next_token }.to raise_error(Flexr::Runtime::TokenTooLargeError)
  end

  it "enforces max_token_size before less can shorten the match" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/a+/) do
        less(2)
        emit :WORD, text
      end
    end

    expect { lexer_class.new("aaaa", max_token_size: 2).tokens }
      .to raise_error(Flexr::Runtime::TokenTooLargeError)
  end

  it "forces progress for explicitly allowed empty matches" do
    lexer_class = Class.new(Flexr::Lexer) do
      option :allow_empty_match
      rule(//, skip: true)
    end

    expect(lexer_class.new("abc").tokens).to eq([])
  end

  it "reports reject as an unsupported runtime action" do
    lexer_class = Class.new(Flexr::Lexer) do
      rule(/a/) { reject }
    end

    expect { lexer_class.new("a").tokens }
      .to raise_error(Flexr::CompileError) { |error| expect(error.diagnostic.code).to eq("FLEXR-E013") }
  end
end
