# frozen_string_literal: true

require "open3"
require "rbconfig"
require "stringio"

RSpec.describe "equal-length overlap diagnostics" do
  let(:source) do
    <<~RUBY
      %%
      [ac]  emit :FIRST
      [bc]  emit :SECOND
      %%
      class OverlapLexer < Flexr::Lexer
      end
    RUBY
  end

  around do |example|
    Dir.mktmpdir("flexr-overlap-") do |directory|
      @path = File.join(directory, "lexer.flexr")
      File.binwrite(@path, source)
      example.run
    end
  end

  def check(*options)
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(["check", @path, *options], out: output, err: errors)
    expect(errors.string).to be_empty
    [status, output.string]
  end

  def infos(*options)
    _status, output = check("--warn", "all", "--format", "json", *options)
    JSON.parse(output).select { |item| item.fetch("code") == "FLEXR-I001" }
  end

  %w[table direct auto].each do |backend|
    it "reports a tie between reachable rules for #{backend}" do
      diagnostics = infos("--backend", backend)
      expect(diagnostics.length).to eq(1)
      expect(diagnostics.first).to include(
        "severity" => "info",
        "message" => 'rule /[bc]/ overlaps rule /[ac]/ at the same length',
        "note" => 'example: "c" selects rule /[ac]/ (1 byte, earlier rule wins)'
      )
      start, finish = diagnostics.first.fetch("location")
      expect(source.byteslice(start...finish)).to eq('[bc]  emit :SECOND')
    end
  end

  it "does not report overlaps at default or none warning levels" do
    [[], ["--warn", "default"], ["--warn", "none"]].each do |options|
      status, output = check("--format", "json", *options)
      expect(status).to eq(0)
      expect(JSON.parse(output)).to be_empty
    end
  end

  it "does not fail warn-as-error for information alone" do
    status, output = check("--warn", "all", "--warn-as-error", "--format", "json")
    expect(status).to eq(0)
    expect(JSON.parse(output).map { |item| item.fetch("severity") }.uniq).to eq(["info"])
  end

  it "still fails warn-as-error for an unreachable-rule warning" do
    File.binwrite(@path, source.sub("[bc]", "[ac]"))
    status, output = check("--warn", "all", "--warn-as-error", "--format", "json")
    expect(status).to eq(1)
    expect(JSON.parse(output).map { |item| item.fetch("code") }).to include("FLEXR-W001", "FLEXR-I001")
  end

  it "renders source context and the input example for humans" do
    status, output = check("--warn", "all", "--color", "never")
    expect(status).to eq(0)
    expect(output).to include(
      'info[FLEXR-I001]: rule /[bc]/ overlaps rule /[ac]/ at the same length',
      "--> #{@path}:3:1", "3 | [bc]  emit :SECOND",
      'note: example: "c" selects rule /[ac]/ (1 byte, earlier rule wins)'
    )
  end

  it "reports one shortest example per later rule even when many inputs overlap" do
    File.binwrite(@path, source.sub("[ac]", "[a-z]+").sub("[bc]", "[a-z]{6,8}"))
    expect(infos.map { |item| item.fetch("note") }).to eq([
      'example: "aaaaaa" selects rule /[a-z]+/ (6 bytes, earlier rule wins)'
    ])
  end

  it "does not count two alternatives of the same rule as an overlap" do
    File.binwrite(@path, source.sub("[ac]", "a|a").sub("[bc]", '"b"'))
    expect(infos).to be_empty
  end

  it "does not count prefix matches of different lengths as an overlap" do
    File.binwrite(@path, source.sub("[ac]", '"a"').sub("[bc]", '"ab"'))
    expect(infos).to be_empty
  end

  it "keeps Unicode examples readable and measures their byte length" do
    File.binwrite(@path, source.sub("[ac]", "[aé]").sub("[bc]", "[bé]"))
    expect(infos.first.fetch("note")).to eq('example: "é" selects rule /[aé]/ (2 bytes, earlier rule wins)')
  end

  it "escapes binary examples in JSON" do
    File.binwrite(@path, source.sub("%%", "%encoding ASCII-8BIT\n%%")
      .sub("[ac]", '\xFF').sub("[bc]", '\xFF'))
    expect(infos.first.fetch("note")).to include('example: "\xFF"', "1 byte, earlier rule wins")
  end

  it "omits invalid UTF-8 examples" do
    File.binwrite(@path, source.sub("[ac]", '\xFF').sub("[bc]", '\xFF'))
    expect(infos).to be_empty
  end

  it "omits examples that need an empty input" do
    File.binwrite(@path, source.sub("%%", "%option allow_empty_match\n%%")
      .sub("[ac]", '""').sub("[bc]", '""'))
    expect(infos).to be_empty
  end

  it "names the lexical state and does not compare separate states" do
    File.binwrite(@path, <<~RUBY)
      %x word
      %%
      c  emit :INITIAL
      <word>[ac]  emit :FIRST
      <word>[bc]  emit :SECOND
      %%
      class OverlapLexer < Flexr::Lexer
      end
    RUBY
    expect(infos.map { |item| item.fetch("note") }).to eq([
      'example: "c" selects rule /[ac]/ in state :word (1 byte, earlier rule wins)'
    ])
  end

  it "does not report a tie when trailing context gives the rules different total lengths" do
    File.binwrite(@path, source.sub("[ac]", "[ac]/d"))
    expect(infos).to be_empty
  end

  it "preserves information in generated and standalone artifacts without making it a warning" do
    output = File.join(File.dirname(@path), "lexer.rb")
    [false, true].each do |standalone|
      generator = Flexr::Generator.new(@path, output: output,
                                      options: { warn_level: :all, warn_as_error: true, standalone: standalone })
      generator.generate
      diagnostic = generator.diagnostics.find { |item| item.code == "FLEXR-I001" }
      expect(diagnostic).not_to be_nil
      expect(diagnostic.warning?).to be(false)
      script = <<~RUBY
        require "json"
        load ARGV.fetch(0)
        info = OverlapLexer.__flexr_compiled.diagnostics.find { |item| item.code == "FLEXR-I001" }
        puts JSON.generate([info.to_h, OverlapLexer.new("abc").tokens])
      RUBY
      result, errors, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script, output)
      expect(status).to be_success, errors
      expect(JSON.parse(result)).to eq([
        JSON.parse(JSON.generate(diagnostic.to_h)), [%w[FIRST a], %w[SECOND b], %w[FIRST c]]
      ])
    end
    expect(Flexr::Generator.new(@path).tap(&:generate).diagnostics.map(&:code)).not_to include("FLEXR-I001")
  end
end
