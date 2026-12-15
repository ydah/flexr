# frozen_string_literal: true

require "minitest/autorun"
require "flexr/native/generator"
require "stringio"

class NativeLexerTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)
  JSON_LEXER = File.join(ROOT, "examples/json/lexer.flexr")
  JSON_INPUT = File.binread(File.join(ROOT, "benchmark/baselines/json.json")).freeze

  def with_native(enabled)
    Flexr.native = enabled
    yield
  ensure
    Flexr.native = true
  end

  def native_calls(method = :scan, &)
    calls = 0
    trace = TracePoint.new(:c_call) do |event|
      calls += 1 if event.method_id == method && event.self.is_a?(Flexr::Native::Table)
    end
    [trace.enable(&), calls]
  end

  def load_json_lexer(source)
    scope = Module.new
    scope.module_eval(source)
    scope.const_get(:JsonExample, false)::Lexer
  end

  def test_gem_dependency_bounds
    gemspec = Gem::Specification.load(File.join(ROOT, "native/flexr-native.gemspec"))
    dependency = gemspec.runtime_dependencies.find { |entry| entry.name == "flexr" }

    refute dependency.match?("flexr", "2.3.0")
    assert dependency.match?("flexr", "3.0.0")
    refute dependency.match?("flexr", "4.0.0")
  end

  def test_runtime_json_matches_ruby
    lexer = load_json_lexer(Flexr::Source.ruby_source(JSON_LEXER))
    lexer.compile!
    expected = with_native(false) { lexer.new(JSON_INPUT).tokens }
    actual, calls = native_calls { lexer.new(JSON_INPUT).each_token.to_a }

    assert_operator calls, :>, 0
    assert_equal expected, actual
  end

  def test_generated_packed_table_matches_ruby_in_both_token_apis
    assert_generated_json_parity(:table, :packed)
  end

  def test_generated_direct_table_matches_ruby_in_both_token_apis
    assert_generated_json_parity(:direct, :direct)
  end

  def assert_generated_json_parity(backend, representation)
    schema = Flexr::Generated::ARTIFACT_SCHEMA_VERSION
    abi = Flexr::Generated::RUNTIME_ABI_VERSION

    options = {backend: backend, table_format: :packed, table_compression: :full}
    artifact = Flexr::Generator.new(JSON_LEXER, options: options).generate
    assert_includes artifact, "# artifact-schema: #{schema}\n"
    assert_includes artifact, "# runtime-abi: #{abi}\n"
    assert_match(/\b#{representation}: \{\s*encoding: :base64, bits: 16\b/, artifact)
    lexer = load_json_lexer(artifact)
    assert lexer.compile!.machines.fetch(:initial).dfa.public_send(representation)

    expected = with_native(false) { lexer.new(JSON_INPUT).tokens }
    batch, batches = native_calls(:materialize) { lexer.new(JSON_INPUT).tokens }
    stream, scans = native_calls { lexer.new(JSON_INPUT).each_token.to_a }

    assert_equal 1, batches
    assert_equal 0, scans
    assert_equal expected, batch
    assert_equal expected, stream
  end

  def test_preserves_ruby_batches_for_artifacts_without_native_actions
    lexer = load_json_lexer(File.read(File.join(ROOT, "benchmark/golden/json_lexer.rb")))
    scanner = lexer.new(JSON_INPUT)
    assert_nil scanner.__flexr_native_cursor
    assert_equal lexer.new(JSON_INPUT).each_token.to_a, scanner.tokens
  end

  def test_disabling_native_works_after_building_the_lexer
    lexer = Class.new(Flexr::Lexer) { rule("a", emit: :A) }
    lexer.compile!
    scanner = lexer.new("a")
    actual, calls = with_native(false) { native_calls { scanner.tokens } }

    assert_equal [[:A, "a"]], actual
    assert_equal 0, calls
  end

  def test_unsafe_scan_conditions_use_ruby
    lexer = Class.new(Flexr::Lexer) do
      rule(/ab+/, emit: :WORD)
      rule("\n", skip: true)
    end
    cases = [
      [+"abb", { freeze_input: false }],
      [StringIO.new("abb"), {}],
      ["abb", { retain_input: false }],
      ["abb", { max_steps: 10 }]
    ]
    cases.each do |input, options|
      actual, calls = native_calls { lexer.new(input, **options).tokens }
      assert_equal [[:WORD, "abb"]], actual
      assert_equal 0, calls
    end
  end

  def test_keeps_rule_order_context_and_unbounded_backup_in_ruby
    lexer = Class.new(Flexr::Lexer) do
      rule("a", emit: :A)
      rule(/a*b/, emit: :AB)
    end
    outcomes, calls = native_calls { lexer.new("aaabaaa").tokens }
    assert_equal [[:AB, "aaab"], [:A, "a"], [:A, "a"], [:A, "a"]], outcomes
    assert_equal 0, calls
  end
end
