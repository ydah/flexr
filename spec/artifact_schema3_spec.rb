# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"

RSpec.describe "artifact schema 3" do
  root = File.expand_path("..", __dir__)

  def capture_payload(source)
    payloads = []
    allow(Flexr::Generated).to receive(:install_compiled!).and_wrap_original do |original, klass, payload|
      payloads << payload
      original.call(klass, payload)
    end
    Flexr::Source.load_ruby(source)
    payloads.last
  end

  def load_failure(generated, prelude = "")
    script = <<~RUBY
      require "flexr"
      #{prelude}
      begin
        load ARGV.fetch(0)
        puts "loaded"
      rescue Flexr::CompileError => error
        puts error.diagnostic.code, error.diagnostic.message, error.diagnostic.note
      end
    RUBY
    library = File.expand_path("../lib", __dir__)
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", library, "-e", script, generated)
    expect(status).to be_success, stderr
    stdout
  end

  def with_spec(source)
    Dir.mktmpdir("flexr-schema3-") do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, source)
      yield path, directory
    end
  end

  let(:capture_lexer) do
    <<~RUBY
      %%
      "if"  [channel: :comment, priority: 10] emit :IF
      (?<name>[a-z]+)  emit :WORD, captures[:name]
      \\s+  skip
      %%
      class SchemaThreeLexer < Flexr::Lexer
      end
    RUBY
  end

  it "records schema 3, runtime ABI 3, and the lexer capabilities in the payload" do
    with_spec(capture_lexer) do |path|
      generated = Flexr::Generator.new(path).generate
      payload = capture_payload(generated)
      stats = StringIO.new
      expect(Flexr::CLI.run(["stats", path], out: stats, err: StringIO.new)).to eq(0)

      expect(generated).to include("# artifact-schema: 3\n", "# runtime-abi: 3\n")
      expect(payload.fetch(:artifact)).to include(schema_version: 3, runtime_abi_version: 3)
      expect(payload.dig(:artifact, :capabilities)).to eq(JSON.parse(stats.string).fetch("capabilities").map(&:to_sym))
      expect(payload.dig(:artifact, :capabilities)).to include(:captures, :channels, :priority)
    end
  end

  it "names every missing capability in FLEXR-E020 instead of per-feature guards" do
    with_spec(capture_lexer) do |path, directory|
      output = File.join(directory, "lexer.rb")
      generated = Flexr::Generator.new(path, output: output).generate
      expect(generated).not_to include("runtime does not support")

      prelude = "Flexr::Runtime.send(:remove_const, :Captures)\nFlexr::Runtime.send(:remove_const, :Channels)"
      code, message, note = load_failure(output, prelude).lines.map(&:chomp)
      expect(code).to eq("FLEXR-E020")
      expect(message).to include("captures, channels")
      expect(note).to include("missing capabilities: captures, channels")
    end
  end

  it "rejects capabilities that this runtime does not know" do
    with_spec(capture_lexer) do |path, directory|
      output = File.join(directory, "lexer.rb")
      generated = Flexr::Generator.new(path, output: output).generate
      File.write(output, generated.sub("capabilities: [:captures,", "capabilities: [:unknown_test_capability, :captures,"))

      code, message, = load_failure(output).lines.map(&:chomp)
      expect(code).to eq("FLEXR-E020")
      expect(message).to include("unknown_test_capability")
    end
  end

  it "rejects recorded capabilities that are not a list of names" do
    with_spec(capture_lexer) do |path, directory|
      output = File.join(directory, "lexer.rb")
      generated = Flexr::Generator.new(path, output: output).generate
      ["nil", '["captures"]'].each do |value|
        File.write(output, generated.sub(/capabilities: \[:captures.*?\]/) { "capabilities: #{value}" })

        code, message, note = load_failure(output).lines.map(&:chomp)
        expect(code).to eq("FLEXR-E020")
        expect(message).to eq("generated artifact is incompatible with this runtime")
        expect(note).to eq("capabilities=#{value}")
      end
    end
  end

  it "reports missing optional rule-selection capabilities" do
    with_spec(capture_lexer) do |path, directory|
      output = File.join(directory, "lexer.rb")
      generated = Flexr::Generator.new(path, output: output).generate
      File.write(output, generated.sub("capabilities: [:captures,", "capabilities: [:token_filters, :reject, :captures,"))
      prelude = <<~RUBY
        [:TokenFilters, :Reject].each do |name|
          Flexr::Runtime.send(:remove_const, name) if Flexr::Runtime.const_defined?(name, false)
        end
      RUBY

      code, message, = load_failure(output, prelude).lines.map(&:chomp)
      expect(code).to eq("FLEXR-E020")
      expect(message).to include("token_filters, reject")
    end
  end

  it "rejects an artifact that flexr 2.3.0 generated with regeneration guidance" do
    fixture = File.join(root, "spec/fixtures/schema2_artifact.rb")
    expect(File.read(fixture)).to include("# artifact-schema: 2\n", "# runtime-abi: 2\n")

    code, message, note = load_failure(fixture).lines.map(&:chomp)
    expect(code).to eq("FLEXR-E020")
    expect(message).to eq("generated artifact is incompatible with this runtime")
    expect(note).to eq("schema_version=2 (expected 3)")
  end

  it "checks recorded capabilities without loading a module that is still autoloaded" do
    with_spec(<<~'RUBY') do |path, directory|
      %%
      [0-9]+$  emit :NUMBER
      \s+  skip
      %%
      class EndAnchorLexer < Flexr::Lexer
      end
    RUBY
      output = File.join(directory, "lexer.rb")
      generated = Flexr::Generator.new(path, output: output).generate
      expect(capture_payload(generated).dig(:artifact, :capabilities)).to include(:end_anchors)

      marker = File.join(directory, "contextual_regexp.rb")
      File.write(marker, "$contextual_regexp_loaded = true\n")
      prelude = <<~PRELUDE
        Flexr::Runtime.send(:remove_const, :ContextualRegexp)
        Flexr::Runtime.autoload(:ContextualRegexp, #{marker.inspect})
      PRELUDE
      expect(load_failure(output, "#{prelude}at_exit { puts $contextual_regexp_loaded.inspect }")).to eq("loaded\nnil\n")
    end
  end

  it "loads every capability the compiler can derive" do
    with_spec(<<~'RUBY') do |path, directory|
      %emits WORD CAPTURE CONTEXT MISC EOF
      %keywords WORD "if"
      %%
      ^z$  [channel: :comment, priority: 2] emit :comment
      (?<head>a)b/"c"  emit :CAPTURE, captures[:head]
      (?<=a)\bb(?=c)  emit :CONTEXT
      [a-z]+  emit :WORD
      "!"  more; emit :MISC
      <<EOF>>  emit :EOF
      %%
      class EveryCapabilityLexer < Flexr::Lexer
      end
    RUBY
      output = File.join(directory, "lexer.rb")
      Flexr::Generator.new(path, output: output).generate
      expect(load_failure(output)).to eq("loaded\n")
    end
  end

  it "packs DFA tables by default and keeps the literal format available" do
    path = File.join(root, "examples/toml/lexer.flexr")
    packed = Flexr::Generator.new(path).generate
    literal = Flexr::Generator.new(path, options: { table_format: :literal }).generate

    expect(packed).to include("encoding: :base64")
    expect(packed).not_to include("transitions: [")
    expect(literal).not_to include("encoding: :base64")
    expect(capture_payload(packed).dig(:artifact, :schema_version)).to eq(3)
    unit = %(title = "flexr"\n[server]\nport = 8080\nhosts = ["a", "b"]\n)
    expect(load_tokens(packed, unit)).to eq(load_tokens(literal, unit))
  end

  it "packs the direct backend's single flattened table by default" do
    path = File.join(root, "examples/json/lexer.flexr")
    packed = Flexr::Generator.new(path).generate
    literal = Flexr::Generator.new(path, options: { table_format: :literal }).generate
    tables = [packed, literal].map { |source| capture_payload(source).dig(:compiled, :machines, :initial, :dfa) }

    expect(tables.first.fetch(:direct)).to include(encoding: :base64, bits: 16, nxt: kind_of(String))
    expect(tables.last.fetch(:direct).fetch(:nxt)).to be_an(Array)
    expect(tables).to all(satisfy { |dfa| !dfa.key?(:packed) && !dfa.key?(:transitions) })
    expect(Flexr::Generated.decode_table(tables.first.fetch(:direct))).to eq(tables.last.fetch(:direct))
    expect(packed.bytesize).to be < literal.bytesize
    unit = %({"a": [1, -2.5e3, true, false, null], "b": "x\\n"})
    expect(load_tokens(packed, unit, "JsonExample")).to eq(load_tokens(literal, unit, "JsonExample"))
  end

  it "stores rule metadata in columns" do
    with_spec(capture_lexer) do |path|
      rules = capture_payload(Flexr::Generator.new(path).generate).fetch(:rules)

      expect(rules).to be_a(Hash)
      expect(rules.fetch(:index)).to eq([0, 1, 2])
      expect(rules.fetch(:priority)).to eq([10, nil, nil])
      expect(rules.fetch(:channel)).to eq([:comment, nil, nil])
      expect(rules.values.map(&:length).uniq).to eq([3])
      expect(rules).not_to include(:emits, :contextual_patterns)
    end
  end

  it "generates identical bytes under different time zones and locales" do
    script = 'STDOUT.binmode; print Flexr::Generator.new(ARGV.fetch(0)).generate'
    outputs = [{ "TZ" => "UTC", "LC_ALL" => "C" }, { "TZ" => "Asia/Tokyo", "LC_ALL" => "en_US.UTF-8" }].map do |env|
      stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, "-I", "lib", "-rflexr", "-e", script,
                                              "examples/json/lexer.flexr", chdir: root, binmode: true)
      expect(status).to be_success, stderr
      stdout
    end
    expect(outputs.uniq.length).to eq(1)
  end

  def load_tokens(source, input, example = "TomlExample")
    namespace = Flexr::Source.load_ruby(source)
    namespace.const_get(example)::Lexer.new(input).tokens
  end
end
