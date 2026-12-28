# frozen_string_literal: true

RSpec.describe "parser states read from grammars" do
  # The accepted token kinds and the shortest path of each state.
  def states(reader, grammar)
    require "flexr/grammar/#{reader}"
    Dir.mktmpdir do |directory|
      path = File.join(directory, "grammar.y")
      File.write(path, grammar)
      Flexr::Grammar.const_get(reader.capitalize).read_with_paths(path).transpose
    end
  end

  def kinds_after(reader, grammar)
    states(reader, grammar).to_h { |kinds, path| [path&.join(" "), kinds] }
  end

  describe "with Lrama" do
    before do
      require "lrama"
    rescue LoadError
      skip "Lrama is needed to read its grammars"
    end

    it "accepts every token before a default reduction, whatever its number is" do
      expect(states("lrama", "%expect 1\n%token A\n%%\ns: s s | A ;\n%%\n")).to eq(
        [[[:A], []], [[:A], ["A"]], [[:A], ["s"]], [[:A], %w[s YYEOF]], [[:A], %w[s s]]]
      )
      rules = Array.new(12) { |index| "| T#{index} U ;" }
      grammar = "%token #{Array.new(12) { |index| "T#{index}" }.join(' ')} U\n%%\ns: #{rules.join(' ').delete(';').delete_prefix('|')} ;\n%%\n"
      kinds = kinds_after("lrama", grammar)
      12.times { |index| expect(kinds.fetch("T#{index} U").size).to eq(13) }
    end

    it "reads character literals, but not the error and end tokens" do
      literals = ['\b', '\t', '\n', '\v', '\13', '\f', '\r', "\\\\", "+"].map { |text| "'#{text}'" }
      kinds = kinds_after("lrama", "%token #{literals.join(' ')} NAME\n%%\ns: #{literals.join(' | ')} | error NAME ;\n%%\n")
      expect(kinds.fetch("")).to eq(["\b", "\t", "\n", "\v", "\f", "\r", "\\", "+"].map(&:to_sym))
      expect(kinds.fetch("YYerror")).to eq([:NAME])
      expect(kinds.fetch("s")).to eq([])
    end

    it "reads every escape of C in character literals" do
      skip "Lrama 0.8.0 rejects these escapes" unless Lrama::Lexer::Token::Char.respond_to?(:codepoint)

      literals = ['\a', "\\'", '\"', '\?', '\101', '\x42', '\u0043', '\U00000044', '\377'].map { |text| "'#{text}'" }
      kinds = kinds_after("lrama", "%token #{literals.join(' ')}\n%%\ns: #{literals.join(' | ')} ;\n%%\n")
      expect(kinds.fetch("")).to eq(["\a", "'", '"', "?", "A", "B", "C", "D", "\xff".b].map(&:to_sym))
    end

    it "uses the standard rules and the parser type of the grammar" do
      option = "%token A B\n%%\ns: option(A) B ;\n%%\n"
      expect(kinds_after("lrama", option)).to include("" => %i[A B], "A" => %i[A B], "option_A" => [:B])
      expect { states("lrama", "%no-stdlib\n#{option}") }
        .to raise_error(Flexr::CompileError, "cannot build Lrama parser states: Parameterized rule does not exist. `option`")

      lookahead = "%token a b c d e\n%%\ns: a x d | b y d | a y e | b x e ;\nx: c ;\ny: c ;\n%%\n"
      expect(states("lrama", lookahead).size + 1).to eq(states("lrama", "%define lr.type ielr\n#{lookahead}").size)
    end

    it "reports grammars that Lrama rejects" do
      expect { states("lrama", "%expect 0\n%token A\n%%\ns: s s | A ;\n%%\n") }.to raise_error(
        Flexr::CompileError, "cannot build Lrama parser states: error: shift/reduce conflicts: 1 found, 0 expected"
      )
      expect { states("lrama", "%token A\n%%\ns: missing ;\n%%\n") }.to raise_error(Flexr::CompileError, /missing/)
    end
  end

  it "reads the states of a Racc grammar with error recovery and a recursive list" do
    kinds = kinds_after("racc", "class P\nrule\n s : s '+' A | error B | list ;\n list : C | list C ;\nend\n")
    expect(kinds).to eq("" => [:C], "s" => [:+], "error" => [:B], "list" => %i[+ A B C], nil => %i[+ A B C], "s $end" => [], 's "+"' => [:A])
  end

  it "reports a wrong number of expected Racc conflicts only if the grammar asks for an error" do
    grammar = "class P\nexpect 2\nrule\n s : s s | A ;\nend\n"
    expect(states("racc", grammar).size).to eq(6)
    expect { states("racc", grammar.sub("expect 2", "expect 2\nerror_on_expect_mismatch")) }.to raise_error(
      Flexr::CompileError, "cannot build Racc parser states: 2 shift/reduce conflicts are expected but 1 shift/reduce conflicts exist"
    )
  end
end
