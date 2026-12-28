# frozen_string_literal: true

RSpec.describe "compiler and generated runtime optimizations" do
  it "keeps the lightweight Unicode runtime version aligned with generated data" do
    expect(Flexr::Unicode::VERSION).to eq(Flexr::Unicode::Data::VERSION)
  end

  def dfa_for(rows, accepting: [])
    accepts = rows.each_index.map do |state|
      if accepting.include?(state)
        [Flexr::Automaton::Acceptance.new(
          rule_index: 0, pattern_index: 0, bol_only: false, end_anchor: false
        )]
      else
        []
      end
    end
    Flexr::Automaton::DFA.new(
      transitions: rows, accepts: accepts, ec: Array.new(128, 0) + Array.new(128, 1),
      class_count: rows.first.length, start: 0, rule_ids: [0]
    )
  end

  it "minimizes equivalent states with Hopcroft partition refinement" do
    original = dfa_for([[1, 2], [1, 3], [1, 3], [3, 3]], accepting: [3])
    minimized = Flexr::Automaton::Minimizer.minimize(original)

    expect(minimized.states).to eq(3)
    inputs = (0..5).flat_map { |length| [0, 127].repeated_permutation(length).to_a }
    inputs.each do |bytes|
      input = bytes.pack("C*")
      expect(minimized.accept?(input)).to eq(original.accept?(input))
    end
  end

  it "folds reachable dead states into the implicit missing transition" do
    original = dfa_for([[1, 2], [nil, nil], [2, 2]], accepting: [2])
    minimized = Flexr::Automaton::Minimizer.minimize(original)

    expect(minimized.states).to eq(2)
    expect(minimized.transitions.fetch(0)).to eq([nil, 1])
    expect(minimized.accept?("\x00".b)).to be(false)
    expect(minimized.accept?("\x80".b)).to be(true)
  end

  it "keeps one start state when the entire language is dead" do
    original = dfa_for([[1, nil], [nil, nil]])
    minimized = Flexr::Automaton::Minimizer.minimize(original)

    expect(minimized.states).to eq(1)
    expect(minimized.transitions).to eq([[nil, nil]])
  end

  it "selects auto backends from representation and lookup costs" do
    dense_rows = Array.new(100) do |state|
      Array.new(16) { |class_id| (state + class_id + 1) % 100 }
    end
    sparse_rows = Array.new(100) do |state|
      Array.new(16).tap { |row| row[state % 16] = (state + 1) % 100 }
    end
    dense = dfa_for(dense_rows)
    sparse = dfa_for(sparse_rows)
    compiled = lambda do |dfa|
      Flexr::Automaton::CompiledSpec.new(
        machines: { initial: Flexr::Automaton::Machine.new(dfa: dfa, state_name: :initial) },
        rules: [], states: [:initial], stats: {}, diagnostics: []
      )
    end

    expect(Flexr::Automaton::BackendCostModel.choose(compiled.call(dense))).to eq(:direct)
    expect(Flexr::Automaton::BackendCostModel.choose(compiled.call(sparse))).to eq(:table)
  end

  it "selects direct dispatch for large tables" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      { "\\p{Greek}+" => "table", "\\p{L}+" => "direct" }.each do |pattern, backend|
        File.write(path, "%backend auto\n%%\n#{pattern}  emit :WORD\n%%\nclass AutoBackendLexer < Flexr::Lexer\nend\n")
        generated = Flexr::Generator.new(path).generate

        expect([pattern, generated[/^# backend: (\w+)/, 1]]).to eq([pattern, backend])
        expect(generated).to include("def __flexr_generated_next_token")
        expect(Flexr::Generator.new(path, options: { standalone: true }).generate)
          .to include("# backend: #{backend}\n", "def __flexr_generated_next_token")
      end
    end
  end

  it "scans large tables with the generated loop" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, <<~'SPEC')
        %backend table
        %x TEXT
        %%
        \p{L}+  emit :WORD
        [0-9]+(\.[0-9]+)?  emit :NUMBER, text.to_f
        \{  push :TEXT; skip
        <TEXT>[^\p{Lu}}]+|\p{Lu}  emit :TEXT
        <TEXT>\}  pop; skip
        [ \n]+  skip
        %%
        class LargeTableLexer < Flexr::Lexer
        end
      SPEC
      generated = Flexr::Source.load_ruby(Flexr::Generator.new(path).generate)::LargeTableLexer
      runtime = Flexr::Source.load_ruby(Flexr::Source.ruby_source(path))::LargeTableLexer
      expect(Flexr::Automaton::BackendCostModel.small?(generated.compile!)).to be(false)

      input = "été 12.5 {a B é} Ω\n" * 40
      expect(generated.new(input).tokens).to eq(runtime.new(input).tokens)
      lexers = [generated, runtime].map { |lexer| lexer.new(input) }
      expect(Array.new(200) { lexers.first.next_token }).to eq(Array.new(200) { lexers.last.next_token })
      expect { generated.new("été 1 ?").tokens }.to raise_error(Flexr::LexError)
    end
  end

  it "shares the rows of a large table that already scanned text" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, "%backend table\n%%\n\\p{L}+  emit :WORD\n[ ]+  skip\n%%\nclass SharedTableLexer < Flexr::Lexer\nend\n")
      lexer = Flexr::Source.load_ruby(Flexr::Generator.new(path).generate)::SharedTableLexer
      tokens = lexer.new("été a Ω").tokens

      expect(Ractor.shareable?(lexer.__flexr_generated_tables)).to be(false)
      Flexr::Generated.shareable!(lexer)
      expect(Ractor.shareable?(lexer.__flexr_generated_tables)).to be(true)
      expect(lexer.new("été a Ω").tokens).to eq(tokens)
    end
  end

  it "selects auto backends using total cost across lexical states" do
    dense = dfa_for(Array.new(4) { |state| Array.new(16) { |class_id| (state + class_id + 1) % 4 } })
    sparse = dfa_for(Array.new(100) do |state|
      Array.new(16).tap { |row| row[state % 16] = (state + 1) % 100 }
    end)
    compiled = Flexr::Automaton::CompiledSpec.new(
      machines: {
        initial: Flexr::Automaton::Machine.new(dfa: dense, state_name: :initial),
        sparse: Flexr::Automaton::Machine.new(dfa: sparse, state_name: :sparse)
      },
      rules: [], states: %i[initial sparse], stats: {}, diagnostics: []
    )

    expect(Flexr::Automaton::BackendCostModel.metrics_for(dense).direct_score).to be <
      Flexr::Automaton::BackendCostModel.metrics_for(dense).table_score
    expect(Flexr::Automaton::BackendCostModel.choose(compiled)).to eq(:table)
  end

  it "estimates the bytes and lookups of dense and packed tables" do
    table = Struct.new(:states, :class_count, :transitions)
    metrics = Flexr::Automaton::BackendCostModel.metrics_for(table.new(2, 3, [[1, nil, nil], [1, 1, nil]]))
    expect(metrics.to_h).to eq(dense_bytes: 24, packed_bytes: 32, lookup_samples: 6)
    expect([metrics.direct_score, metrics.table_score]).to eq([30, 50])
    expect(Flexr::Automaton::BackendCostModel.metrics_for(table.new(1, 20, [[nil] * 20])).lookup_samples).to eq(16)
  end

  it "chooses the generated fast path independently for each lexical state" do
    Dir.mktmpdir do |directory|
      source = File.join(directory, "states.flexr")
      output = File.join(directory, "states.generated.rb")
      File.write(source, <<~RUBY)
        %x context
        %%
        a+  emit :WORD
        <context>b/c+  emit :B
        %%
        class StateSpecificScannerLexer < Flexr::Lexer
        end
      RUBY
      Flexr::Generator.new(source, output: output).generate
      klass = load_fixture(output)::StateSpecificScannerLexer
      lexer = klass.new("a")
      machines = klass.compile!.machines

      expect(lexer.send(:__flexr_generated_fast_path?, machines.fetch(:initial).dfa)).to be(true)
      expect(lexer.send(:__flexr_generated_fast_path?, machines.fetch(:context).dfa)).to be(false)
    end
  end
end
