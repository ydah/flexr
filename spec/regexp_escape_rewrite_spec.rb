# frozen_string_literal: true

require "stringio"

RSpec.describe "regexp escape rewrites" do
  it "provides concrete examples and their limits for unsupported escapes" do
    {
      'a\Kb' => ['rule(/a/, followed_by: /b/) { begin_state :suffix }',
                  'state(:suffix) { rule(/b/) { begin_state :initial; emit :B } }', "in :initial", "unused state name"],
      '(a|b)\g<1>' => ['rule(/[ab]{2}/)', "non-recursive", "recursive calls need a parser or state stack"],
      '\c?' => ['rule(/\x7F/)', "after matching a non-ASCII subject", "hexadecimal code of the intended byte"]
    }.each do |source, expected|
      expect { Flexr::Regexp::Parser.new(source, encoding: Encoding::BINARY).parse }
        .to raise_error(Flexr::UnsupportedRegexpError) do |error|
          expect(error.diagnostic.code).to eq("FLEXR-E014")
          expect(error.diagnostic.help).to include(*expected, "keep the action")
        end
    end
  end

  it "inlines the called expression rather than repeating the captured text" do
    dfa = Flexr.compile_pattern(/[ab]{2}/)
    ["", "a", "aa", "ab", "ba", "bb", "ac", "aba"].each do |input|
      expect(dfa.accept?(input)).to eq(/\A(a|b)\g<1>\z/.match?(input))
    end
    expect(dfa.accept?("ab")).to be(true)
    expect(/\A(a|b)\1\z/.match?("ab")).to be(false)
  end

  it "rewrites the ambiguous control escape as the byte that the regexp literal means" do
    dfa = Flexr.compile_pattern(/\x7F/)
    (0..127).each do |byte|
      expect(dfa.accept?(byte.chr)).to eq(/\A\c?\z/.match?(byte.chr)), "byte #{byte}"
    end
  end

  %i[table direct auto firstmatch].each do |backend|
    it "preserves the match-reset suffix and its location with #{backend}" do
      lexer = Class.new(Flexr::Lexer) do
        backend backend
        option :experimental if backend == :firstmatch
        token_kind :struct
        rule(/a/, followed_by: /b/) { begin_state :suffix }
        state(:suffix) do
          rule(/b/) do
            begin_state :initial
            emit :B
          end
        end
        rule(/./m) { emit :OTHER }
      end

      ["", "a", "b", "ab", "ac", "aabac", "ababa", "\nab\nab"].each do |input|
        expected = []
        offset = 0
        while (match = /a\Kb/.match(input, offset))
          expected << [match[0], match.begin(0), match.end(0)]
          offset = match.end(0)
        end
        [input, StringIO.new(input)].each do |source|
          instance = lexer.new(source, chunk_size: 1)
          actual = instance.tokens.select { |token| token.type == :B }.map do |token|
            [token.value, token.location.byte_begin, token.location.byte_end]
          end
          expect(actual).to eq(expected)
          expect(instance.state).to eq(:initial)
        end
      end
      expect(lexer.new("aabac").tokens.map { |token| [token.type, token.value] })
        .to eq([[:OTHER, "a"], [:B, "b"], [:OTHER, "a"], [:OTHER, "c"]])
    end
  end
end
