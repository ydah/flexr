# frozen_string_literal: true

require "stringio"

RSpec.describe "compiler diagnostic locations" do
  around do |example|
    Dir.mktmpdir("flexr-compiler-locations") do |directory|
      @path = File.join(directory, "lexer.flexr")
      @output_path = File.join(directory, "lexer.rb")
      example.run
    end
  end

  def write_spec(body)
    body = "%%\n#{body}" unless body.start_with?("%")
    @source = "# UTF-8: é\n#{body}\n%%\nclass CompilerLocationFixture < Flexr::Lexer\nend\n"
    File.binwrite(@path, @source)
  end

  def span(statement)
    offset = @source.b.index(statement.b)
    [offset, offset + statement.bytesize]
  end

  def check
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(["check", @path, "--format", "json"], out: output, err: errors)
    [status, JSON.parse(output.string + errors.string)]
  end

  {
    "FLEXR-E005" => "a*  skip",
    "FLEXR-E007" => "a{1001}  skip",
    "FLEXR-E014" => "(?>a|ab)c  skip"
  }.each do |code, statement|
    it "locates #{code} in both check output and generator errors" do
      write_spec("z  skip\n#{statement}")

      status, diagnostics = check

      expect(status).to eq(1)
      expect(diagnostics.one?).to be(true)
      expect(diagnostics.first).to include("code" => code, "location" => span(statement))
      expect { Flexr::Generator.new(@path).generate }.to raise_error(Flexr::CompileError) do |error|
        expect(error.diagnostic.code).to eq(code)
        expect(error.diagnostic.location).to eq(span(statement))
      end
    end
  end

  it "locates errors in trailing context and preserves their exception class" do
    statement = "a/(?>b|bc)d  skip"
    write_spec(statement)

    expect { Flexr::Generator.new(@path).generate }.to raise_error(Flexr::UnsupportedRegexpError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E014")
      expect(error.diagnostic.location).to eq(span(statement))
    end
  end

  it "preserves regexp rewrite examples in check JSON and generator errors" do
    {
      'x.*?(?:end|n)' => 'rule(/x(?:(?!end|n).)*(?:end|n)/)',
      '\"a??\"' => 'rule(/"[^"\n]*"/)',
      '\q' => 'rule(/q/)',
      '\"(?>.*)\"' => 'rule(/"(?>[^"\n]*)"/)',
      '(a|b)+\1' => 'rule(/(?:aa|bb)/)',
      '(a|b)+\k<1>' => 'rule(/(?:aa|bb)/)',
      '(?<word>a|b)+\k<word>' => 'rule(/(?:aa|bb)/)',
      '(a)?(?(1)b|c)' => 'rule(/(?:ab|c)/)',
      '\Ga' => 'rule(/a/)',
      '[\A]' => 'rule(/[A]/)',
      '[\B]' => 'rule(/[B]/)',
      '[\G]' => 'rule(/[G]/)',
      '[\z]' => 'rule(/[z]/)',
      '[\Z]' => 'rule(/[Z]/)',
      'a\Kb' => 'rule(/a/, followed_by: /b/) { begin_state :suffix }',
      '(a|b)\g<1>' => 'rule(/[ab]{2}/)',
      '[\K]' => 'rule(/[K]/)',
      '[\g]' => 'rule(/[g]/)',
      '[\X]' => 'rule(/[X]/)'
    }.each do |regexp, example|
      write_spec("#{regexp}  emit :A")

      status, diagnostics = check

      expect(status).to eq(1)
      help = diagnostics.first.fetch("help")
      expect(help).to include(example, "keep the action")
      expect { Flexr::Generator.new(@path).generate }.to raise_error(Flexr::UnsupportedRegexpError) do |error|
        expect(error.diagnostic.help).to eq(help)
      end
    end
  end

  it "accepts absence statically and identifies the firstmatch restriction at the rule" do
    statement = "x(?~ab)  emit :A"
    write_spec(statement)
    expect(check).to eq([0, []])
    expect(Flexr::Generator.new(@path).generate).to include("x(?~ab)")

    write_spec("%backend firstmatch\n%%\n#{statement}")
    status, diagnostics = check
    expect(status).to eq(1)
    expect(diagnostics.first).to include("code" => "FLEXR-E014", "location" => span(statement))
    expect(diagnostics.first.fetch("help")).to include("backend :table")
  end

  it "preserves the suggested match-reset suffix location in generated code" do
    write_spec(<<~RUBY)
      %token_kind struct
      %x suffix
      %%
      a/b  begin_state :suffix
      <suffix>b  begin_state :initial; emit :B
      (?m:.)  emit :OTHER
    RUBY
    Flexr::Generator.new(@path, output: @output_path).generate
    klass = load_fixture(@output_path)::CompilerLocationFixture

    ["aabac", StringIO.new("aabac")].each do |input|
      tokens = klass.new(input, chunk_size: 1).tokens
      expect(tokens.map { |token| [token.type, token.value, token.location.byte_begin, token.location.byte_end] })
        .to eq([[:OTHER, "a", 0, 1], [:B, "b", 2, 3], [:OTHER, "a", 3, 4], [:OTHER, "c", 4, 5]])
    end
  end

  it "locates regexp errors when empty matches bypass the initial validation" do
    statement = "(?>a|ab)c  skip"
    write_spec("%option allow_empty_match\n%%\n#{statement}")

    expect { Flexr::Generator.new(@path).generate }.to raise_error(Flexr::UnsupportedRegexpError) do |error|
      expect(error.diagnostic.location).to eq(span(statement))
    end
  end

  it "locates rule warnings and keeps one undeclared-token warning at its first emitting rule" do
    statement = "(a)+/b+  emit :B"
    write_spec("%emits A\n%%\nz  emit :A\n#{statement}\nc  emit :B")

    status, diagnostics = check
    expected_codes = %w[FLEXR-W003 FLEXR-W012 FLEXR-W013 FLEXR-W014]

    expect(status).to eq(0)
    warnings = diagnostics.reject { |item| item.fetch("code") == "FLEXR-W016" }
    expect(warnings.map { |item| item.fetch("code") }).to match_array(expected_codes)
    expect(warnings.map { |item| item.fetch("location", nil) }.uniq).to eq([span(statement)])
    expect(warnings.to_h { |item| [item.fetch("code"), item.fetch("message")] }).to include(
      "FLEXR-W003" => "rule /(a)+/, followed_by: /b+/ uses variable-length trailing context",
      "FLEXR-W012" => "rule /(a)+/, followed_by: /b+/ cannot use region acceleration with trailing context",
      "FLEXR-W013" => "rule /(a)+/, followed_by: /b+/ uses a capturing group; flexr treats it as non-capturing"
    )

    generator = Flexr::Generator.new(@path, output: @output_path)
    generator.generate
    generated_warnings = generator.diagnostics.reject { |item| item.code == "FLEXR-W016" }
    expect(generated_warnings.map(&:code)).to match_array(expected_codes)
    expect(generated_warnings.map(&:location).uniq).to eq([span(statement)])
    expect(generated_warnings.map(&:message)).to match_array(warnings.map { |item| item.fetch("message") })

    klass = load_fixture(@output_path)::CompilerLocationFixture
    expect(klass.__flexr_compiled.diagnostics.map(&:to_h))
      .to eq(generated_warnings.map(&:to_h))
  end

  it "locates firstmatch warnings at the later rule" do
    statement = "aa  skip"
    write_spec("%backend firstmatch\n%%\na  skip\n#{statement}")

    status, diagnostics = check

    expect(status).to eq(0)
    expect(diagnostics.find { |item| item.fetch("code") == "FLEXR-W010" })
      .to include("location" => span(statement),
                  "message" => "firstmatch rule /a/ and rule /aa/ may change longest-match semantics")
  end

  it "reports undeclared tokens of a lexer with keywords only if it uses emits" do
    rules = "%keywords ID \"if\" \"yes\" => :TRUE\n%%\n[a-z]+  emit :ID\n1  emit :NUMBER"
    undeclared = lambda do |source|
      write_spec(source)
      check.fetch(1).select { |item| item.fetch("code") == "FLEXR-W014" }.map { |item| item.fetch("message") }
    end

    expect(undeclared.call(rules)).to be_empty
    expect(undeclared.call("%emits OTHER\n#{rules}")).to eq(["token :NUMBER is not declared by emits"])
  end

  it "locates the first block emitting a token even when later rules use emit options" do
    statement = "a  emit :B; emit :C"
    write_spec("%emits A\n%%\n#{statement}\nb  emit :B")

    status, diagnostics = check
    warnings = diagnostics.select { |item| item.fetch("code") == "FLEXR-W014" }

    expect(status).to eq(0)
    expect(warnings.map { |item| item.fetch("message") })
      .to eq(["token :B is not declared by emits", "token :C is not declared by emits"])
    expect(warnings.map { |item| item.fetch("location") }).to eq([span(statement), span(statement)])
  end

  it "renders compiler error source context through the CLI" do
    write_spec("(?>a|ab)c  skip")
    output = StringIO.new
    errors = StringIO.new

    status = Flexr::CLI.run(["check", @path, "--color", "never"], out: output, err: errors)

    expect(status).to eq(1)
    expect(output.string).to be_empty
    expect(errors.string).to include("error[FLEXR-E014]", "  --> #{@path}:3:1\n",
                                    "3 | (?>a|ab)c  skip\n", "  | ^",
                                    "flexr accepts (?>X)")
  end

  it "leaves location absent when compiling a runtime rule without source metadata" do
    lexer = Class.new(Flexr::Lexer) { rule(/a*/, skip: true) }

    expect { lexer.compile! }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E005")
      expect(error.diagnostic.message).to eq("rule /a*/ can match an empty string")
      expect(error.diagnostic.help).to include("call less 0")
      expect(error.diagnostic.location).to be_nil
    end
  end
end
