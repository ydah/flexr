# frozen_string_literal: true

require "minitest/autorun"
require "flexr/native"
require "stringio"

class NativeLexerTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)

  def with_native(enabled)
    Flexr.native = enabled
    yield
  ensure
    Flexr.native = true
  end

  def native_calls
    calls = 0
    trace = TracePoint.new(:c_call) do |event|
      calls += 1 if event.method_id == :scan && event.self.is_a?(Flexr::Native::Table)
    end
    [trace.enable { yield }, calls]
  end

  def test_runtime_and_generated_json_match_ruby
    path = File.join(ROOT, "examples/json/lexer.flexr.rb")
    source = File.read(path)
    direct = Flexr::Generator.new(path, options: {backend: :direct}).generate
    packed = Flexr::Generator.new(path, options: {backend: :table, table_format: :packed, table_compression: :full}).generate
    input = File.binread(File.join(ROOT, "benchmark/baselines/json.json")).freeze
    [source, direct, packed].each do |specification|
      scope = Module.new
      scope.module_eval(specification)
      lexer = scope.const_get(:JsonExample)::Lexer
      dfa = lexer.compile!.machines.fetch(:initial).dfa
      assert dfa.packed if specification == packed
      expected = with_native(false) { lexer.new(input).tokens }
      actual, calls = native_calls { lexer.new(input).each_token.to_a }

      assert_operator calls, :>, 0
      assert_equal expected, actual
    end
  end

  def test_disabling_native_works_after_building_the_lexer
    lexer = Class.new(Flexr::Lexer) { rule("a", emit: :A) }
    lexer.compile!
    scanner = lexer.new("a".freeze)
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
      ["abb".freeze, { retain_input: false }],
      ["abb".freeze, { max_steps: 10 }]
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
    outcomes, calls = native_calls { lexer.new("aaabaaa".freeze).tokens }
    assert_equal [[:AB, "aaab"], [:A, "a"], [:A, "a"], [:A, "a"]], outcomes
    assert_equal 0, calls
  end
end
