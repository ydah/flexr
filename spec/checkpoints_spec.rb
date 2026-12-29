# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"

RSpec.describe "lexer checkpoints and seeking" do
  let(:words) do
    Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/[a-zé]+/, emit: :WORD)
      rule(/\n/, skip: true)
      rule(/^!/, emit: :BOL)
      rule(/!/, emit: :OTHER)
    end
  end

  it "restores a saved stack, accumulated text, and coordinates on the owning lexer" do
    klass = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule('"') do
        push(:quoted)
        more
        emit(:OPEN)
      end
      state :quoted do
        rule(/[^"]+/) do
          more
          skip
        end
        rule('"') do
          pop
          emit(:STRING)
        end
      end
    end
    lexer = klass.new(StringIO.new("\"é\nx\""), chunk_size: 1)
    expect(lexer.next_token.type).to eq(:OPEN)
    bookmark = lexer.checkpoint
    first = lexer.next_token
    expect(first.value.b).to eq("\"é\nx\"".b)
    expect(first.location).to have_attributes(byte_begin: 0, byte_end: 6, line_begin: 1, line_end: 2)
    expect(bookmark).to be_frozen

    expect(lexer.restore(bookmark)).to be(lexer)
    expect([lexer.state, lexer.byte_pos, lexer.lineno]).to eq([:quoted, 1, 1])
    expect(lexer.next_token).to eq(first)
    expect(lexer.state).to eq(:initial)
    expect { klass.new("\"é\nx\"").restore(bookmark) }.to raise_error(ArgumentError, /checkpoint/)
    expect { lexer.dup.restore(bookmark) }.to raise_error(ArgumentError, /checkpoint/)
  end

  it "restores a pending token and allows an EOF action to fire again without refunding work" do
    klass = Class.new(Flexr::Lexer) do
      rule("a", skip: true)
      on_eof { emit(:EOF, "") }
    end
    lexer = klass.new("a", max_steps: 100)
    pending = lexer.emit(:BEFORE, "pending")
    bookmark = lexer.checkpoint
    pending[0] = :CHANGED
    lexer.skip
    expect(lexer.next_token).to eq([:EOF, ""])
    expect(lexer.next_token).to be_nil
    work = lexer.steps

    lexer.restore(bookmark)
    expect(lexer.steps).to eq(work)
    expect(lexer.tokens).to eq([[:BEFORE, "pending"], [:EOF, ""]])
    expect(lexer.steps).to be > work
  end

  it "drops the pending token, the text that more keeps, and the finished EOF action on a seek" do
    keeping = Class.new(Flexr::Lexer) do
      rule("a") do
        more
        emit(:A)
      end
      rule("b", emit: :B)
    end
    lexer = keeping.new("aab")
    expect(lexer.tokens).to eq([[:A, "a"], [:A, "aa"], [:B, "aab"]])
    lexer.seek(0).next_token
    expect(lexer.seek(1).tokens).to eq([[:A, "a"], [:B, "ab"]])
    lexer.emit(:BEFORE, "pending")
    expect(lexer.seek(3).tokens).to eq([])

    ending = Class.new(Flexr::Lexer) do
      rule("a", skip: true)
      on_eof { emit(:EOF, "") }
    end
    lexer = ending.new("aa")
    expect(lexer.tokens).to eq([[:EOF, ""]])
    expect(lexer.seek(2).tokens).to eq([[:EOF, ""]])
  end

  it "seeks by byte while preserving the lexical stack and recomputing locations without executing rules" do
    actions = []
    klass = Class.new(Flexr::Lexer) do
      token_kind :struct
      state :inside do
        rule(/[a-zé]+/) do
          actions << text
          emit(:WORD)
        end
        rule(/^!/, emit: :BOL)
      end
    end
    lexer = klass.new("é\n!a")
    lexer.push(:inside)

    expect(lexer.seek(3)).to be(lexer)
    expect(actions).to be_empty
    expect([lexer.state, lexer.byte_pos, lexer.lineno, lexer.beginning_of_line?]).to eq([:inside, 3, 2, true])
    expect(lexer.next_token).to have_attributes(type: :BOL, value: "!")
    expect(lexer.next_token.location).to have_attributes(byte_begin: 4, line_begin: 2, column_begin: 2)
    lexer.seek(0)
    expect(lexer.next_token.location).to have_attributes(byte_begin: 0, column_begin: 1, column_end: 2)
    expect(lexer.pop).to eq(:initial)
  end

  it "leaves the cursor and previous match unchanged after an invalid seek" do
    lexer = words.new("é\n!a")
    first = lexer.next_token

    expect { lexer.seek(1) }.to raise_error(ArgumentError, /UTF-8/)
    expect { lexer.seek(8) }.to raise_error(RangeError)
    expect { lexer.seek(-1) }.to raise_error(RangeError)
    expect { lexer.seek(1.0) }.to raise_error(ArgumentError, /Integer/)
    expect([lexer.byte_pos, lexer.lineno, lexer.text, lexer.last_location]).to eq([2, 1, "é", first.location])
    expect(lexer.next_token.type).to eq(:BOL)
  end

  it "seeks through buffered IO without reading ahead or pinning discarded input" do
    io = StringIO.new("aé\n!a")
    lexer = words.new(io, chunk_size: 2)
    lexer.buffer.ensure_available?(2)

    expect { lexer.seek(2) }.to raise_error(ArgumentError, /UTF-8/)
    expect { lexer.seek(4) }.to raise_error(RangeError)
    expect([io.pos, lexer.byte_pos]).to eq([2, 0])
    expect(lexer.next_token.value.b).to eq("aé".b)
    lexer.seek(1)
    expect(lexer.next_token.value.b).to eq("é".b)

    dropping = words.new(StringIO.new("a\n!a"), retain_input: false, chunk_size: 1)
    early = dropping.checkpoint
    dropping.next_token
    expect { dropping.restore(early) }.to raise_error(RangeError, /discarded/)
    expect { dropping.seek(0) }.to raise_error(RangeError, /discarded/)
    expect(dropping.byte_pos).to eq(1)
    expect(dropping.next_token.type).to eq(:BOL)
  end

  it "can seek back through retained more text until the buffer discards it" do
    klass = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule("a", emit: :A)
      rule("b") do
        more
        emit(:B)
      end
      rule("c", emit: :C)
    end
    lexer = klass.new(StringIO.new("abc"), retain_input: false, chunk_size: 1)
    lexer.next_token
    token = lexer.next_token
    bookmark = lexer.checkpoint

    expect(lexer.seek(1).next_token).to eq(token)
    lexer.restore(bookmark)
    expect(lexer.next_token.value).to eq("bc")
    expect { lexer.restore(bookmark) }.to raise_error(RangeError, /discarded/)
  end

  it "can seek to any byte in binary mode and resume after a halt" do
    klass = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      token_kind :struct
      rule(/[\x80-\xBF]/n, emit: :TAIL)
    end
    lexer = klass.new("é")
    lexer.on_error = ->(_) { :halt }
    expect(lexer.next_token).to be_nil
    halted = lexer.checkpoint

    token = lexer.seek(1).next_token
    expect(token.value.b).to eq("\xA9".b)
    expect(token.location).to have_attributes(byte_begin: 1, column_begin: 2)
    expect(lexer.restore(halted).next_token).to be_nil
  end

  describe "seeking from every position to every byte" do
    let(:text) { "é!\n!ab\n\n!é漢!\nb" }

    let(:lexer) do
      Class.new(Flexr::Lexer) do
        token_kind :struct
        rule(/[a-zé]+/, emit: :WORD)
        rule(/\n/, emit: :LINE)
        rule(/^!/, emit: :BOL)
        rule(/!/, emit: :OTHER)
        rule(/漢/, emit: :KANJI)
      end
    end

    # The tokens from a byte on, found without flexr. Every position is a line, a column, and a byte.
    def expected_tokens(text, from)
      place = lambda do |byte|
        before = text.byteslice(0, byte)
        [before.count("\n") + 1, before.length - (before.rindex("\n") || -1)]
      end
      tokens = []
      while (part = text.byteslice(from..)[/\A(?:[a-zé]+|.)/m])
        bol = from.zero? || text.getbyte(from - 1) == 0x0a
        type = { "\n" => :LINE, "漢" => :KANJI, "!" => bol ? :BOL : :OTHER }.fetch(part, :WORD)
        tokens << [type, part, from, *place.call(from), *place.call(from + part.bytesize)]
        from += part.bytesize
      end
      tokens
    end

    def rest(scanner)
      scanner.tokens.filter_map do |token|
        at = token.location
        [token.type, token.value, at.byte_begin, at.line_begin, at.column_begin, at.line_end, at.column_end] unless token.type == :EOF
      end
    end

    it "continues like a lexer that read up to there" do
      0.upto(text.bytesize) do |target|
        0.upto(expected_tokens(text, 0).length + 1) do |count|
          scanner = lexer.new(text)
          count.times { scanner.next_token }
          if text.byteslice(target..).valid_encoding?
            expect(rest(scanner.seek(target))).to eq(expected_tokens(text, target)), "from token #{count} to byte #{target}"
          else
            expect { scanner.seek(target) }.to raise_error(ArgumentError, "seek must end at a UTF-8 codepoint boundary")
          end
        end
      end
    end

    it "does so for a stream, or reports that it has not read or has discarded the byte" do
      reached = [1, 2, 3, 5, 8].product([true, false]).flat_map do |chunk_size, retain_input|
        0.upto(text.bytesize).flat_map do |target|
          0.upto(expected_tokens(text, 0).length).filter_map do |count|
            scanner = lexer.new(StringIO.new(text), chunk_size: chunk_size, retain_input: retain_input)
            count.times { scanner.next_token }
            scanner.seek(target)
            expect(rest(scanner)).to eq(expected_tokens(text, target)), "from token #{count} to byte #{target} by #{chunk_size}"
            target
          rescue RangeError
            nil
          rescue ArgumentError
            expect(text.byteslice(target..)).not_to be_valid_encoding
            nil
          end
        end
      end
      expect(reached.uniq).to eq(0.upto(text.bytesize).select { |target| text.byteslice(target..).valid_encoding? })
    end
  end

  it "adds positioning to an existing installed ABI 2 artifact" do
    fixture = File.expand_path("fixtures/generated.rb", __dir__)
    scope = Module.new
    load fixture, scope
    lexer = scope::GeneratedFixture::Lexer.new("12 34")
    bookmark = lexer.checkpoint

    expect(lexer.seek(3).next_token).to eq([:INT, 34])
    expect(lexer.restore(bookmark).next_token).to eq([:INT, 12])
  end

  it "has the same positioning and EOF behavior in runtime, generated and standalone lexers" do
    source = <<~'RUBY'
      %token_kind struct
      %%
      [a-zé]+  emit :WORD
      \n  skip
      ^!  emit :BOL
      <<EOF>>  emit(:EOF, "")
      %%
      class ReplayingLexer < Flexr::Lexer
      end
    RUBY
    consumer = <<~'RUBY'
      require "json"
      load ARGV.first
      lexer = ReplayingLexer.new("é\n!b")
      checkpoint = lexer.checkpoint
      lexer.seek(3)
      rows = lexer.tokens.map { |token| [token.type, token.value, token.location.to_h] }
      lexer.restore(checkpoint)
      puts JSON.generate([rows, lexer.next_token.value, lexer.byte_pos, lexer.lineno])
    RUBY
    Dir.mktmpdir("flexr-checkpoints-") do |directory|
      path = File.join(directory, "lexer.flexr")
      generated = File.join(directory, "lexer.generated.rb")
      standalone = File.join(directory, "lexer.standalone.rb")
      File.binwrite(path, source)
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate

      outcomes = [runtime_file(path), generated, standalone].map do |file|
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../lib", __dir__)) unless file == standalone
        output, errors, status = Open3.capture3(*command, "-e", consumer, file)
        expect(status).to be_success, errors
        JSON.parse(output)
      end
      expect(outcomes.uniq.length).to eq(1)
      expect(outcomes.first.drop(1)).to eq(["é", 2, 1])
      expect(outcomes.first.first.map(&:first)).to eq(%w[BOL WORD EOF])
    end
  end
end
