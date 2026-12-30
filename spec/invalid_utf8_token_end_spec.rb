# frozen_string_literal: true

RSpec.describe "tokens before stray UTF-8 continuation bytes" do
  {
    "no condition" => "",
    "a line anchor" => "^1  emit :X\n",
    "lookahead" => "1(?=b)  emit :X\n",
    "trailing context" => "1/b  emit :X\n",
    "reject" => "1  reject!\n"
  }.each do |name, rule|
    it "keeps the whole token in a lexer with #{name}" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "lexer.flexr")
        File.write(path, "%%\n[a-zé]+  emit :ID\n#{rule}%%\nclass StrayByteLexer < Flexr::Lexer\nend\n")
        input = "abé\x80c\x80".b.force_encoding(Encoding::UTF_8)
        [Flexr::Source.ruby_source(path), Flexr::Generator.new(path).generate].each do |source|
          lexer = Flexr::Source.load_ruby(source).const_get(:StrayByteLexer)
          [input, pipe_with(input)].each do |text|
            expect(lexer.new(text, error_mode: :token, chunk_size: 1).tokens)
              .to eq([[:ID, "abé"], [:error, "\x80"], [:ID, "c"], [:error, "\x80"]])
          end
        end
      end
    end
  end

  it "names the unexpected character of a stream in a generated lexer" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, "%%\n[a-z]+  emit :ID\n%%\nclass StreamErrorLexer < Flexr::Lexer\nend\n")
      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(path).generate).const_get(:StreamErrorLexer)

      expect { lexer.new(StringIO.new("abあ"), chunk_size: 3, retain_input: false).tokens }
        .to raise_error(Flexr::LexError, 'unexpected byte "\xE3" of "あ" (U+3042)')
    end
  end

  it "does not end a token inside a character" do
    buffer = Flexr::Runtime::Buffer.new("aé字\x80".b)

    expect((0..7).select { |position| buffer.utf8_boundary?(position) }).to eq([0, 1, 3, 6, 7])
  end
end
