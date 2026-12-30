# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"

RSpec.describe "profile-guided generation" do
  around do |example|
    Dir.mktmpdir("flexr-profile-") do |directory|
      @directory = directory
      example.run
    end
  end

  let(:source) do
    <<~'RUBY'
      %token_kind struct
      %%
      [a-z]+  emit :WORD
      [ \r\n]+  skip
      "!"  emit :BANG
      "é"  emit :ACCENT
      %%
      class ProfileFixtureLexer < Flexr::Lexer
      end
    RUBY
  end
  let(:spec_path) { write_file("lexer.flexr", source) }
  let(:output) { File.join(@directory, "lexer.rb") }

  def write_file(name, contents)
    path = File.join(@directory, name)
    File.binwrite(path, contents)
    path
  end

  def run_cli(*args)
    stdout = StringIO.new
    stderr = StringIO.new
    status = Flexr::CLI.run(args, out: stdout, err: stderr)
    [status, stderr.string]
  end

  def generate(*, lexer_spec: spec_path)
    status, error = run_cli("generate", lexer_spec, *, "-o", output)
    expect(status).to eq(0), error
    File.binread(output).force_encoding(Encoding::UTF_8)
  end

  def lexer_from(ruby_source)
    scope = Flexr::Source.load_ruby(ruby_source)
    scope::ProfileFixtureLexer
  end

  def metadata(artifact, label)
    line = artifact.lines.find { |entry| entry.start_with?("# #{label}: ") }
    expect(line).not_to be_nil
    JSON.parse(line.delete_prefix("# #{label}: "))
  end

  it "uses corpus-dependent strategies and preserves frozen and mutable token locations" do
    training = "#{'a' * 512}#{' ' * 512}!é\n" * 12
    long = write_file("long.txt", training)
    short = write_file("short.txt", "a !é\n" * 12)
    profiled = generate("--profile", long, "--backend", "direct", "--table-format", "packed")
    short_profile = generate("--profile", short, "--backend", "direct", "--table-format", "packed")

    expect(metadata(profiled, "profile-strategies")).not_to eq(metadata(short_profile, "profile-strategies"))
    expected = lexer_from(Flexr::Source.ruby_source(spec_path))
    actual = lexer_from(profiled)
    native_scans = 0
    trace = TracePoint.new(:c_call) do |event|
      native_scans += 1 if event.method_id == :skip && event.self.is_a?(StringScanner)
    end
    actual_tokens = trace.enable { actual.new(training.dup.freeze).tokens }
    expect(actual_tokens).to eq(expected.new(training.dup.freeze).tokens)
    expect(native_scans).to be_positive

    [training, "a é!\n#{'b' * 96}!"].each do |input|
      [input.dup, input.dup.freeze].each do |value|
        options = {filename: "sample.txt", freeze_input: false}
        expect(actual.new(value, **options).tokens).to eq(expected.new(value, **options).tokens)
      end
    end
    [actual, expected].each do |lexer|
      expect { lexer.new(training.dup.freeze, max_token_size: 16).tokens }
        .to raise_error(Flexr::Runtime::TokenTooLargeError)
    end
  end

  it "reproduces bytes when globs overlap and keeps corpus paths and text out of the header" do
    first = write_file("first.txt", "a" * 40)
    second = write_file("second.txt", "secretsample" * 16)
    glob = File.join(@directory, "*.txt")
    first_output = generate("--profile", first, "--profile", glob, "--profile", second)
    second_output = generate("--profile", second, "--profile", first)

    expect(first_output).to eq(second_output)
    expect(metadata(first_output, "profile")).to include("files" => 2, "bytes" => 232, "tokens" => 2)
    header = first_output.lines.grep(/\A# profile/).join
    expect(header).not_to include(first, second, "secretsample")
  end

  it "keeps the DFA path for a frozen string in another encoding" do
    grammar = <<~RUBY
      %encoding ASCII-8BIT
      %%
      a+  emit :AS
      .  emit :BYTE
      %%
      class ProfileFixtureLexer < Flexr::Lexer
      end
    RUBY
    path = write_file("binary.flexr", grammar)
    corpus = write_file("binary.txt", "#{'a' * 512}x" * 4)
    profiled = generate("--profile", corpus, lexer_spec: path)
    expect(metadata(profiled, "profile-strategies").fetch("whole_tokens").fetch("initial")).to include("a".ord)

    input = "aax".encode(Encoding::UTF_16LE).freeze
    expect(lexer_from(profiled).new(input).tokens).to eq(lexer_from(Flexr::Source.ruby_source(path)).new(input).tokens)
  end

  [
    ["%encoding ASCII-8BIT", '[^\n]+  emit :LINE', "#{"\xffa".b * 256}\n".b * 4, :byteindex],
    [nil, "a+b  emit :AB\na+  emit :A", "#{'a' * 512}b\n" * 4, :skip]
  ].each do |encoding, rules, corpus_text, method|
    it "runs the profiled #{method} loop across direct and packed tables" do
      grammar = <<~RUBY
        %token_kind struct
        #{encoding}
        %%
        #{rules}
        "\\n"  skip
        %%
        class ProfileFixtureLexer < Flexr::Lexer
        end
      RUBY
      path = write_file("loop.flexr", grammar)
      corpus = write_file("loop.txt", corpus_text)
      profiled = generate("--profile", corpus, "--backend", "direct", "--table-format", "packed", lexer_spec: path)
      expected = lexer_from(Flexr::Source.ruby_source(path))
      actual = lexer_from(profiled)
      input = corpus_text.dup.freeze
      calls = 0
      trace = TracePoint.new(:c_call) { |event| calls += 1 if event.method_id == method }
      expect(trace.enable { actual.new(input).tokens }).to eq(expected.new(input).tokens)
      expect(calls).to be_positive
    end
  end

  it "offloads a UTF-8 cycle with an accepting partial iteration only after profiling" do
    grammar = <<~'RUBY'
      %token_kind struct
      %%
      (?:éx)+(?:é)?  emit :PAIRS
      [ !\n]+  skip
      %%
      class ProfileFixtureLexer < Flexr::Lexer
      end
    RUBY
    path = write_file("cycle.flexr", grammar)
    training = "#{'éx' * 256}é!\n" * 3
    corpus = write_file("cycle.txt", training)
    profiled = generate("--profile", corpus, "--backend", "direct", lexer_spec: path)
    ordinary = generate(lexer_spec: path)
    explicit = lexer_from(Flexr::Source.ruby_source(path, "%accel strscan\n#{grammar}"))
    expect(metadata(profiled, "profile-strategies").fetch("whole_tokens").fetch("initial")).to include(0xc3)
    expect(ordinary).not_to include("FLEXR_GENERATED_PROFILE_WHOLE_TOKENS")
    expect(explicit.compile!.machines.fetch(:initial).whole_tokens&.[](0xc3)).to be_nil

    expected = lexer_from(Flexr::Source.ruby_source(path))
    actual = lexer_from(profiled)
    [training.freeze, training.b.freeze, "éxéxé!!éx"].each do |input|
      calls = 0
      trace = TracePoint.new(:c_call) do |event|
        calls += 1 if event.method_id == :skip && event.self.is_a?(StringScanner)
      end
      expect(trace.enable { actual.new(input).tokens }).to eq(expected.new(input).tokens)
      expect(calls).to be_positive
    end

    invalid = ("éxé".b + "\xff".b).force_encoding(Encoding::UTF_8).freeze
    calls = 0
    trace = TracePoint.new(:c_call) { |event| calls += 1 if event.method_id == :skip && event.self.is_a?(StringScanner) }
    expect { trace.enable { actual.new(invalid).tokens } }.to raise_error(Flexr::LexError) { |error| expect(error.byte_pos).to eq(5) }
    expect(calls).to eq(0)

    standalone = generate("--profile", corpus, "--standalone", lexer_spec: path)
    File.binwrite(output, standalone)
    runner = <<~'RUBY'
      load ARGV.fetch(0)
      source = "éxéxé\n".b.freeze
      scans = 0
      trace = TracePoint.new(:c_call) do |event|
        scans += 1 if event.method_id == :skip && event.self.is_a?(StringScanner)
      end
      token = trace.enable { ProfileFixtureLexer.new(source).tokens }.fetch(0)
      abort "wrong verified scan" unless [token.type, token.value, token.location.byte_end] == [:PAIRS, "éxéxé".b, 8] && scans == 1
    RUBY
    _out, err, status = Open3.capture3({"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil}, RbConfig.ruby, "--disable-gems", "-e", runner, output)
    expect(status).to be_success, err
  end

  it "keeps a hot structured branch in the DFA when reachable accepts select different rules" do
    grammar = <<~'RUBY'
      %%
      (?:ab)+  emit :PAIRS
      (?:ab)+!  emit :BANG
      "\n"  skip
      %%
      class ProfileFixtureLexer < Flexr::Lexer
      end
    RUBY
    path = write_file("ambiguous-cycle.flexr", grammar)
    corpus = write_file("ambiguous-cycle.txt", "#{'ab' * 256}\n" * 3)
    artifact = generate("--profile", corpus, lexer_spec: path)
    expect(metadata(artifact, "profile-strategies").fetch("whole_tokens")).to eq({})
    expect(lexer_from(artifact).new("abab!\nab").tokens).to eq([[:BANG, "abab!"], [:PAIRS, "ab"]])
  end

  it "verifies three- and four-byte scalar ranges and keeps only single-entry cycles" do
    grammar = <<~'RUBY'
      %%
      (?:[界語🦀-🦃]x)+  emit :WIDE
      (?:ab|acb)+  emit :COMPLEX
      "\n"  skip
      %%
      class ProfileFixtureLexer < Flexr::Lexer
      end
    RUBY
    path = write_file("wide-cycle.flexr", grammar)
    training = "#{'界x🦀x語x🦃x' * 120}\n#{'🦀x界x' * 120}\n#{'abacb' * 160}\n" * 2
    corpus = write_file("wide-cycle.txt", training)
    artifact = generate("--profile", corpus, lexer_spec: path)
    plans = metadata(artifact, "profile-strategies").fetch("whole_tokens").fetch("initial")
    expect(plans).to include(0xe7, 0xf0)
    expect(plans).not_to include("a".ord)
    expect(lexer_from(artifact).new(training.freeze).tokens).to eq(lexer_from(Flexr::Source.ruby_source(path)).new(training).tokens)
  end

  it "does not run top-level code or rule blocks when profiling" do
    path = write_file("opaque.flexr", <<~RUBY)
      %%
      [a-z]+  raise "rule was executed"
      %%
      raise "top level was executed"
      class ProfileFixtureLexer < Flexr::Lexer
      end
    RUBY
    corpus = write_file("opaque.txt", "abc")

    expect(generate("--profile", corpus, lexer_spec: path)).to include("# profile:")
  end

  it "reads the corpus in binary mode on Windows" do
    stub_const("File::ALT_SEPARATOR", "\\")
    stub_const("File::NONBLOCK", File::WRONLY)
    corpus = write_file("windows.txt", "a\r\n")

    expect(metadata(generate("--profile", corpus), "profile")).to include("bytes" => 3, "tokens" => 2)
  end

  it "executes the profiled standalone artifact without the Flexr gem" do
    value = "#{'a' * 512} !é"
    corpus = write_file("standalone.txt", "#{value}\n" * 12)
    generate("--profile", corpus, "--standalone")
    script = <<~'RUBY'
      load ARGV.fetch(0)
      actual = ProfileFixtureLexer.new(ARGV.fetch(1).freeze).tokens.map(&:type)
      abort "unexpected tokens: #{actual.inspect}" unless actual == %i[WORD BANG ACCENT]
    RUBY
    environment = {"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil}
    _stdout, stderr, status = Open3.capture3(environment, RbConfig.ruby, "--disable-gems", "-e", script, output, value)

    expect(status).to be_success, stderr
  end

  it "reports an unmatched glob without replacing an existing artifact" do
    contents = "existing artifact"
    write_file("lexer.rb", contents)
    status, error = run_cli("generate", spec_path, "--profile", File.join(@directory, "missing-*.txt"), "-o", output)

    expect(status).not_to eq(0)
    expect(error.lines.first).to match(/profile.*(no |match|regular file)/i)
    expect(File.binread(output)).to eq(contents)
  end

  it "rejects output paths that would overwrite a corpus file" do
    contents = "a" * 64
    corpus = write_file("training.txt", contents)
    status, error = run_cli("generate", spec_path, "--profile", corpus, "-o", corpus)

    expect(status).not_to eq(0)
    expect(error).to match(/distinct|same file|overwrite|collision/i)
    expect(File.binread(corpus)).to eq(contents)
  end

  it "rejects a profile for rules that depend on the previous token" do
    corpus = write_file("training.txt", "a" * 64)
    filtered = write_file("filtered.flexr", source.sub("emit :BANG") { "[after_token: [:WORD]] emit :BANG" })
    status, error = run_cli("generate", filtered, "--profile", corpus, "-o", output)

    expect([status, error.lines.first]).to eq([2, "error: --profile does not support after_token: or not_after_token: rules\n"])
    expect(File).not_to exist(output)
  end

  [%w[--eval], %w[--backend firstmatch]].each do |flags|
    it "rejects a profile with #{flags.join(' ')}" do
      corpus = write_file("training.txt", "a" * 64)
      status, error = run_cli("generate", spec_path, "--profile", corpus, *flags, "-o", output)

      expect(status).not_to eq(0)
      expect(error.lines.first).to include(flags.last)
      expect(File).not_to exist(output)
    end
  end
end
