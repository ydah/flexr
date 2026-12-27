# frozen_string_literal: true

require "stringio"

RSpec.describe "IO input" do
  let(:rules) do
    <<~RULES
      \\s+  skip
      [a-z]+$  emit :LAST
      \\p{L}+  emit :WORD
      \\d+  emit :INT
      \\d+\\.\\.\\d+  emit :RANGE
      [.]  { emit(:DOT, text) }
    RULES
  end
  let(:text) { "ab é1..2 cd\n1.. foo\nxyz " * 40 }

  def lexers
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, "%token_kind struct\n%%\n#{rules}%%\nclass IOLexer < Flexr::Lexer\nend\n")
      [Flexr::Source.ruby_source(path), Flexr::Generator.new(path).generate].each do |source|
        yield Flexr::Source.load_ruby(source).const_get(:IOLexer), directory
      end
    end
  end

  it "reads the converted text of an IO with an internal encoding" do
    lexers do |lexer, directory|
      expected = lexer.new(text).tokens
      path = File.join(directory, "input.txt")
      %w[ISO-8859-1 UTF-16LE].each do |encoding|
        File.binwrite(path, text.encode(encoding))
        [1, 7, 64 * 1024].product([true, false]).each do |chunk_size, retain_input|
          options = { chunk_size: chunk_size, retain_input: retain_input }
          File.open(path, "rb:#{encoding}:UTF-8") { |file| expect(lexer.new(file, **options).tokens).to eq(expected), "#{encoding} #{options}" }
        end
        File.open(path, "rb:#{encoding}:UTF-8") do |file|
          expect(lexer.new(file, max_buffer_size: text.bytesize, max_token_size: 100).tokens).to eq(expected)
        end
        File.open(path, "rb:#{encoding}:UTF-8") do |file|
          expect { lexer.new(file, max_buffer_size: text.bytesize - 1, max_token_size: 100).tokens }.to raise_error(Flexr::Runtime::BufferTooLargeError)
        end
      end
    end
  end

  it "keeps the bytes of a converting IO for binary lexers" do
    klass = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      rule(/[^\n]+/n, emit: :BYTES)
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "input.txt")
      File.binwrite(path, "\xE9".b)
      File.open(path, "rb:ISO-8859-1:UTF-8") { |file| expect(klass.new(file).tokens.map { |_, value| value.b }).to eq(["\xE9".b]) }
    end
  end

  it "gives the same tokens and locations as String input" do
    lexers do |lexer, directory|
      expected = lexer.new(text).tokens
      path = File.join(directory, "input.txt")
      File.binwrite(path, text)
      [1, 7, 64, 64 * 1024].each do |chunk_size|
        [true, false].each do |retain_input|
          options = { chunk_size: chunk_size, retain_input: retain_input }
          inputs = [StringIO.new(text), pipe_with(text), File.open(path, "rb")]
          inputs.each { |input| expect(lexer.new(input, **options).tokens).to eq(expected), "#{input.class} #{options}" }
          inputs.each(&:close)
        end
      end
    end
  end

  it "returns a token from a pipe before the writer closes it" do
    lexers do |lexer|
      reader, writer = IO.pipe
      writer << "ab 1"
      expect(lexer.new(reader, chunk_size: 1).next_token.type).to eq(:WORD)
    ensure
      [reader, writer].each(&:close)
    end
  end

  it "does not take a short read from another reader as the end" do
    lexers do |lexer|
      chunks = ["ab", " 1", ".", ".2"]
      reader = Object.new
      reader.define_singleton_method(:read) { |_size| chunks.shift }
      expect(lexer.new(reader).tokens.map(&:type)).to eq(%i[WORD RANGE])

      chunks = ["ab", " 1"]
      overridden = StringIO.new("unused")
      overridden.define_singleton_method(:read) { |_size| chunks.shift }
      expect(lexer.new(overridden).tokens.map(&:type)).to eq(%i[WORD INT])
    end
  end

  it "keeps a whole token before a stray continuation byte" do
    lexers do |lexer|
      input = "xyz abc\x80".b.force_encoding(Encoding::UTF_8)
      expected = [[:WORD, "xyz"], [:WORD, "abc"], [:error, "\x80"]]
      [input, *[1, 3, 64].map { |size| [pipe_with(input), size] }].each do |source, chunk_size|
        scanner = lexer.new(source, error_mode: :token, chunk_size: chunk_size || 64)
        expect(scanner.tokens.map { |token| [token.type, token.value] }).to eq(expected)
      end
    end
  end

  it "stops at max_buffer_size after the tokens that fit" do
    lexers do |lexer|
      scanner = lexer.new(StringIO.new("ab 12 cd"), max_buffer_size: 5)
      expect(scanner.next_token.value).to eq("ab")
      expect { scanner.next_token }.to raise_error(Flexr::Runtime::BufferTooLargeError)
    end
  end
end
