# frozen_string_literal: true

require "stringio"

RSpec.describe "pattern algebra" do
  it "distinguishes fixed concatenation from repetition in trailing diagnostics" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/x+/, followed_by: pattern("a") + pattern("b"), emit: :FIXED)
      rule(/y+/, followed_by: pattern(/a+/) + pattern("b"), emit: :VARIABLE)
    end
    warnings = lexer.compile!.diagnostics.select { |diagnostic| diagnostic.code == "FLEXR-W003" }

    expect(warnings.map(&:message)).to contain_exactly(a_string_including("/y+/"))
  end

  it "warns about actual regexp captures without treating algebra as capture syntax" do
    dsl.rule(dsl.pattern(/(a)/) | "b", emit: :CAPTURED)
    dsl.rule(dsl.pattern("x") | "y", emit: :LITERAL)
    warnings = dsl.compile!.diagnostics.select { |diagnostic| diagnostic.code == "FLEXR-W013" }

    expect(warnings.map(&:message)).to contain_exactly(a_string_including("/(a)/"))
  end

  let(:dsl) { Class.new(Flexr::Lexer) }

  it "copies literal input and builds immutable, Ractor-shareable values" do
    literal = +"alpha"
    value = dsl.pattern(literal, [/b[ae]/, ["gamma"]])
    literal.replace("changed")
    dfa = Flexr.compile_pattern(value)

    expect(value).to be_frozen
    expect(Ractor.shareable?(value)).to be(true)
    expect(%w[alpha ba gamma].all? { |input| dfa.accept?(input) }).to be(true)
    expect(dfa.accept?("changed")).to be(false)
  end

  it "uses union, concatenation, intersection, difference and complement as DFA languages" do
    identifier = dsl.pattern(/[a-z_][a-z0-9_]*/)
    short = dsl.pattern(/.{1,8}/m)
    identifier = (identifier & short) - %w[if while]
    identifier &= !dsl.pattern(/.*__.*/m)
    fragment = dsl.pattern("#") + identifier
    dfa = Flexr.compile_pattern(fragment | ".")

    expect(%w[#a #a_1 #abcdefgh .].all? { |input| dfa.accept?(input) }).to be(true)
    expect(%w[#if #while #a__b #abcdefghi ..].any? { |input| dfa.accept?(input) }).to be(false)
  end

  it "limits complement to the subject alphabet" do
    value = dsl.pattern("x") + !dsl.pattern("é")
    dfa = Flexr.compile_pattern(value)

    expect(%W[x xあ xéé x\n].all? { |input| dfa.accept?(input) }).to be(true)
    expect(dfa.accept?("xé")).to be(false)
    expect(dfa.accept?("x\xED\xA0\x80".b)).to be(false)
  end

  it "ends upto at the first delimiter even when the delimiter overlaps itself" do
    value = dsl.pattern("<") + dsl.upto("aba")
    dfa = Flexr.compile_pattern(value)

    expect(dfa.accept?("<é\naba")).to be(true)
    expect(dfa.accept?("<ababa")).to be(false)
    expect(dfa.accept?("<ab")).to be(false)
  end

  it "rejects patterns without a value and regexp sources that are not one string" do
    [-> { dsl.pattern }, -> { dsl.pattern(/a/, regexp: "b") }, -> { dsl.pattern(regexp: /b/) }].each do |build|
      expect(&build).to raise_error(Flexr::CompileError, "pattern requires Regexp, String, or Pattern values") do |error|
        expect(error.diagnostic.code).to eq("FLEXR-E018")
      end
    end
  end

  it "requires upto matches to end on a scalar boundary in UTF-8" do
    value = dsl.upto(/\xC3/n)
    expect { Flexr.compile_pattern(value) }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E029")
    end
    binary = Flexr.compile_pattern(value, encoding: Encoding::BINARY)
    expect(binary.accept?("a\xC3".b)).to be(true)
  end

  it "diagnoses empty intersections, full subtractions, and nullable rules" do
    left = dsl.pattern("a")
    [left & "b", left - /[ab]/].each do |value|
      expect { Flexr.compile_pattern(value) }.to raise_error(Flexr::CompileError) do |error|
        expect(error.diagnostic.code).to eq("FLEXR-E029")
        expect(error.diagnostic.message).to include("empty")
      end
    end
    expect { Flexr.compile_pattern(!left) }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E005")
    end
  end

  it "shows a concrete witness when a subtraction removes nothing" do
    dsl.rule(dsl.pattern(/[ab]/) - "cat", emit: :LETTER)
    warning = dsl.compile!.diagnostics.find { |diagnostic| diagnostic.code == "FLEXR-W021" }

    expect(warning.message).to include("removes no")
    expect(warning.note).to include('"cat"')
  end

  it "reports measured state growth and attributes it to the operation" do
    value = dsl.pattern(/(?:aaa)+/) & dsl.pattern(/(?:aaaaaaa)+/)
    dsl.rule(value, emit: :PERIOD)
    compiled = dsl.compile!
    warning = compiled.diagnostics.find { |diagnostic| diagnostic.code == "FLEXR-W011" }
    operations = compiled.stats.fetch(:initial).fetch(:pattern_operations)

    expect(warning.message).to include("intersection")
    expect(operations).to include(a_hash_including(operation: :intersection, result_states: 22))
    expect { Flexr.compile_pattern(value, options: { max_dfa_states: 16 }) }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E006")
      expect(error.diagnostic.message).to include("&")
    end
  end

  it "rejects firstmatch bodies that would otherwise use Ruby regexp selection" do
    dsl.backend :firstmatch
    dsl.rule(dsl.pattern("x") - "y", emit: :X)

    expect { dsl.compile! }.to raise_error(Flexr::UnsupportedRegexpError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E014")
      expect(error.diagnostic.help).to include("backend :table")
    end
  end

  it "keeps pattern values on the DFA scanner with explicit whole-token acceleration" do
    dsl.accel :strscan
    dsl.rule(dsl.pattern("ab"), emit: :AB)

    expect(dsl.compile!.machines.fetch(:initial).whole_tokens).to be_nil
    expect(dsl.new("ab").tokens).to eq([[:AB, "ab"]])
  end

  it "expands named patterns without executing the Ruby footer" do
    Dir.mktmpdir("flexr-pattern-cli") do |dir|
      path = File.join(dir, "lexer.flexr")
      File.write(path, <<~RULES)
        IDENT [a-z]+
        %%
        {IDENT}  emit :IDENT
        %%
        raise "generation executed the specification"
        class NamedPatternLexer < Flexr::Lexer
        end
      RULES

      expect { Flexr::Generator.new(path).generate }.not_to raise_error
      { "explain" => "[a-z]+", "dot" => "accept=0" }.each do |command, expected|
        output = StringIO.new
        errors = StringIO.new
        status = Flexr::CLI.run([command, path], out: output, err: errors)
        expect(status).to eq(0), errors.string
        expect(output.string).to include(expected)
      end
    end
  end

  it "reports samples for both operands of an empty intersection" do
    dsl.rule(dsl.pattern("a") & dsl.pattern("b"), emit: :DEAD)

    expect { dsl.compile! }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E029")
      expect(error.diagnostic.message).to include('"a" & "b"')
      expect(error.diagnostic.note).to include('left operand accepts "a"', 'right operand accepts "b"')
    end
  end

  it "locates a nullable named expression across line endings" do
    Dir.mktmpdir("flexr-pattern-diagnostic") do |dir|
      path = File.join(dir, "lexer.flexr")
      statement = "{EMPTY}  emit :EMPTY"
      source = <<~RULES
        # é
        EMPTY a*
        %%
        #{statement}
        %%
        class NamedPatternLexer < Flexr::Lexer
        end
      RULES
      [source, source.gsub("\n", "\r\n")].each do |fixture|
        File.binwrite(path, fixture)
        errors = StringIO.new
        status = Flexr::CLI.run(["check", path, "--format", "json"], out: StringIO.new, err: errors)

        expect(status).to eq(1)
        start = fixture.b.index(statement)
        diagnostic = JSON.parse(errors.string).fetch(0)
        expect(diagnostic).to include("code" => "FLEXR-E005", "location" => [start, start + statement.bytesize])
      end
    end
  end
end
