# frozen_string_literal: true

require "stringio"
require "open3"

RSpec.describe "v2 runtime contracts" do
  it "uses immutable Data records with read-only indexing and replacement" do
    location = Flexr::Runtime::Location.new(byte_begin: 0, byte_end: 1, column_values: [1, 2])
    token = Flexr::Runtime::Token.new(type: :A, value: "a", location: location)
    expect(token).to be_a(Data)
    expect(location).to be_a(Data)
    expect([token[:type], token[1], token["location"], token[-1]])
      .to eq([:A, "a", location, location])
    expect { token[:type] = :B }.to raise_error(NoMethodError)
    expect { token.value = "b" }.to raise_error(NoMethodError)
    expect(token.with(value: "b").value).to eq("b")
    expect(token.value).to eq("a")
    expect([location.column_begin, location.column_end]).to eq([1, 2])
    expect(location.to_h).to include(column_begin: 1, column_end: 2)
    expect(location.with).to eq(location)
    expect(location.with(byte_begin: 9).column_end).to eq(2)
    expect(location.with(column_begin: nil).column_begin).to be_nil
    other_columns = Flexr::Runtime::Location.new(byte_begin: 0, byte_end: 1, column_values: [3, 4])
    expect(other_columns).not_to eq(location)
    expect(location.with.hash).to eq(location.hash)
    expect(Ractor.shareable?(location)).to be(true)
  end

  it "rejects unknown error modes before inspecting input" do
    lexer = Class.new(Flexr::Lexer) { rule(/a/, skip: true) }
    ["", "a", StringIO.new("a")].each do |input|
      expect { lexer.new(input, error_mode: :typo) }.to raise_error(ArgumentError, /unsupported error_mode/)
    end
  end

  it "rejects ABI 1 generated artifacts with regeneration advice" do
    artifact = Flexr::Generated.artifact_metadata.merge(schema_version: 1, runtime_abi_version: 1)
    expect { Flexr::Generated.validate_artifact!(artifact) }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.code).to eq("FLEXR-E020")
      expect(error.diagnostic.help).to include("regenerate")
    end
    expect(Flexr::Generated.artifact_metadata).to include(schema_version: 3, runtime_abi_version: 3)
  end

  %i[table direct auto firstmatch].each do |backend|
    it "shares generated #{backend} tables while keeping lexer instances local to each Ractor" do
      Dir.mktmpdir do |directory|
        source = File.join(directory, "ractor.flexr")
        output = File.join(directory, "ractor.rb")
        File.write(source, <<~RUBY)
          %token_kind struct
          %backend #{backend}
          %%
          [a-z]+  emit :WORD
          [0-9]+  emit :INT, text.to_i
          "!"  emit :BANG
          [ ]+  skip
          %%
          class RactorGeneratedFixture < Flexr::Lexer
          end
        RUBY
        Flexr::Generator.new(source, output: output).generate
        load output
        klass = RactorGeneratedFixture
        expect(Flexr::Generated.shareable!(klass)).to eq(klass)
        expect(Ractor.shareable?(klass.__flexr_compiled)).to be(true)
        workers = Array.new(2) do
          Ractor.new(klass) do |shared|
            shared.new("abc 12!").tokens.map { |token| [token.type, token.value] }
          end
        end
        results = workers.map { |worker| worker.respond_to?(:value) ? worker.value : worker.take }
        expect(results).to eq(Array.new(2) { [[:WORD, "abc"], [:INT, 12], [:BANG, "!"]] })
      ensure
        Object.send(:remove_const, :RactorGeneratedFixture) if Object.const_defined?(:RactorGeneratedFixture, false)
      end
    end
  end

  it "preserves whole-token acceleration plans when sharing generated tables" do
    Dir.mktmpdir do |directory|
      source = File.join(directory, "accelerated.flexr")
      output = File.join(directory, "accelerated.rb")
      File.write(source, <<~RUBY)
        %accel strscan
        %%
        x[0-9]+;  emit :NUMBER
        %%
        class AcceleratedRactorFixture < Flexr::Lexer
        end
      RUBY
      Flexr::Generator.new(source, output: output).generate
      load output
      original = AcceleratedRactorFixture.__flexr_compiled.machines.fetch(:initial).whole_tokens
      expect(original.fetch("x".ord)).not_to be_nil
      Flexr::Generated.shareable!(AcceleratedRactorFixture)
      shared = AcceleratedRactorFixture.__flexr_compiled.machines.fetch(:initial).whole_tokens
      expect(shared).to eq(original)
      expect(Ractor.shareable?(shared)).to be(true)
      worker = Ractor.new { AcceleratedRactorFixture.new("x123;").tokens }
      result = worker.respond_to?(:value) ? worker.value : worker.take
      expect(result).to eq([[:NUMBER, "x123;"]])
    ensure
      Object.send(:remove_const, :AcceleratedRactorFixture) if Object.const_defined?(:AcceleratedRactorFixture, false)
    end
  end

  it "rejects closure-based runtime specifications when requesting Ractor sharing" do
    lexer = Class.new(Flexr::Lexer) { rule(/a/) { emit :A } }
    expect { Flexr::Generated.shareable!(lexer) }.to raise_error(ArgumentError, /generated.*method actions/)
  end

  it "keeps local variables in opaque actions and rejects sharing closures" do
    Dir.mktmpdir do |directory|
      source = File.join(directory, "closure.flexr")
      output = File.join(directory, "closure.rb")
      File.write(source, <<~'RULES')
        %%
        a  prefix = "captured"; emit :A, "#{prefix}"
        %%
        class CapturedRactorFixture < Flexr::Lexer
        end
      RULES
      Flexr::Generator.new(source, output: output).generate
      load output
      expect(CapturedRactorFixture.new("a").tokens).to eq([[:A, "captured"]])
      expect { Flexr::Generated.shareable!(CapturedRactorFixture) }.to raise_error(ArgumentError, /captured closures/)
    ensure
      Object.send(:remove_const, :CapturedRactorFixture) if Object.const_defined?(:CapturedRactorFixture, false)
    end
  end

  it "keeps captured locals that shadow runtime methods" do
    text = line = lineno = "captured"
    lexer = Class.new(Flexr::Lexer) do
      rule(/a/) { emit :A, [text, line, lineno] }
    end
    expect(lexer.new("a").tokens).to eq([[:A, ["captured"] * 3]])
    expect { Flexr::Generated.shareable!(lexer) }.to raise_error(ArgumentError)
  end

  it "rejects firstmatch reference patterns before preparing Ractor data" do
    Dir.mktmpdir do |directory|
      source = File.join(directory, "reference.flexr")
      output = File.join(directory, "reference.rb")
      File.write(source, <<~'RUBY')
        %backend firstmatch
        %%
        \p{L}+  emit :WORD
        %%
        class ReferenceRactorFixture < Flexr::Lexer
        end
      RUBY
      Flexr::Generator.new(source, output: output).generate
      load output
      expect(ReferenceRactorFixture.new("é").tokens).to eq([[:WORD, "é"]])
      expect { Flexr::Generated.shareable!(ReferenceRactorFixture) }
        .to raise_error(ArgumentError, /firstmatch reference patterns/)
      expect(ReferenceRactorFixture.new("a").tokens).to eq([[:WORD, "a"]])
    ensure
      Object.send(:remove_const, :ReferenceRactorFixture) if Object.const_defined?(:ReferenceRactorFixture, false)
    end
  end

  it "shares standalone firstmatch data in a fresh Ruby process without the gem" do
    Dir.mktmpdir do |directory|
      source = File.join(directory, "standalone.flexr")
      output = File.join(directory, "standalone.rb")
      script = File.join(directory, "run.rb")
      File.write(source, <<~RUBY)
        %backend firstmatch
        %%
        a  emit :A
        %%
        class StandaloneRactorFixture < Flexr::Lexer
        end
      RUBY
      Flexr::Generator.new(source, output: output, options: { standalone: true }).generate
      File.write(script, <<~RUBY)
        load ARGV.fetch(0)
        Flexr::Generated.shareable!(StandaloneRactorFixture)
        worker = Ractor.new { StandaloneRactorFixture.new("a").tokens }
        result = worker.respond_to?(:value) ? worker.value : worker.take
        abort "standalone Ractor token mismatch" unless result == [[:A, "a"]]
      RUBY
      _output, errors, status = Open3.capture3({ "RUBYOPT" => nil }, RbConfig.ruby, "--disable-gems", script, output)
      expect(status).to be_success, errors
    end
  end
end
