# frozen_string_literal: true

require "stringio"

RSpec.describe "matches with end conditions" do
  rules = {
    "trailing context" => ["[a-z]+/[ ]*\\(  emit :CALL", [%i[CALL ID ID]], "f (g) h"],
    "a trailer that starts but does not match" => ["[a-z]+/ab  emit :BODY", [%i[BODY ID ID]], "xab abz"],
    "competing bodies of trailing context" => ["[a-z]+/[a-z]*;  emit :BODY", [%i[BODY ID]], "abc; de"],
    "a trailer as long as another match" => ["ab/cd  emit :SHORT", [%i[SHORT ID ID]], "abcd abcde"],
    "a trailer beyond the step limit" => ["[a-z]+/[a-z]*;  emit :BODY", [%i[BODY ID]], "#{'a' * 300}; de"],
    "a trailer with a condition" => ["[a-z]+/;$  emit :LAST", [%i[ID LAST]], "ab;c;"],
    "lookahead" => ["[a-z]+(?=\\()  emit :CALL", [%i[CALL ID ID]], "f(g) h"],
    "a failed condition on the longest match" => ["[a-z]+[0-9]+$  emit :LAST", [%i[ID LAST]], "ab1 ab1"],
    "a line start" => ["^[a-z]+  [priority: 1] emit :FIRST", [%i[FIRST ID FIRST]], "ab cd\nab"],
    "a word boundary" => ["if\\b  [priority: 1] emit :IF", [%i[IF ID]], "if ifx"],
    "lookbehind" => ["(?<=\\()[a-z]+  [priority: 1] emit :ARG", [%i[ID ARG]], "f(g"]
  }

  rules.each do |name, (rule, (expected), input)|
    it "scans #{name} the same way from a String and an IO" do
      Dir.mktmpdir do |directory|
        source = "%%\n#{rule}\n[a-z]+  emit :ID\n(?m:.)  skip\n%%\nclass Lexer < Flexr::Lexer\nend\n"
        path = File.join(directory, "lexer.flexr")
        File.write(path, source)
        generated = Flexr::Source.load_ruby(Flexr::Generator.new(path).generate)::Lexer
        runtime = Flexr::Source.load_ruby(Flexr::Source.ruby_source(path, source))::Lexer

        [generated, runtime].each do |lexer|
          expect(lexer.new(input).tokens.map(&:first)).to eq(expected)
          expect(lexer.new(StringIO.new(input)).tokens).to eq(lexer.new(input).tokens)
        end
      end
    end
  end

  it "rejects a match that ends inside a character of invalid input" do
    rules = proc do
      rule(/[a-z]+/, emit: :ID)
      rule(/#.*$/, skip: true)
    end
    input = "ab\x80 cd".b.force_encoding(Encoding::UTF_8)
    string, io = [input, StringIO.new(input)].map { |source| Class.new(Flexr::Lexer, &rules).new(source, error_mode: :token) }

    expect(string.tokens).to eq(io.tokens)
  end

  it "does not evaluate lookahead at each accepting state of a String" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+(?!\()/, emit: :ID)
      rule(/[a-z]+/, emit: :CALL)
    end.new("abcdefgh")
    allow(lexer).to receive(:consume_step!).and_call_original
    lexer.next_token

    expect(lexer).to have_received(:consume_step!).at_most(1).time
  end
end
