# frozen_string_literal: true

require "minitest/autorun"
require "flexr/native/generator"
require "tmpdir"

class NativeBatchTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)

  def generate(path)
    source = Flexr::Generator.new(path, options: {backend: :direct}).generate
    Flexr::Source.load_ruby(source)
  end

  def materializations(&)
    calls = 0
    trace = TracePoint.new(:c_call) do |event|
      calls += 1 if event.method_id == :materialize && event.self.is_a?(Flexr::Native::Table)
    end
    [trace.enable(&), calls]
  end

  def test_materializes_real_json_from_verified_actions
    lexer = generate(File.join(ROOT, "examples/json/lexer.flexr"))::JsonExample::Lexer
    input = '{ "strings": ["", "é", "\\u00e9"], "values": [null, true, false, -0, 1.23e4] }'
    expected = lexer.new(input).tokens
    [input, input.b.freeze].each do |source|
      tokens, calls = materializations { lexer.new(source).tokens }
      assert_equal 1, calls
      assert_equal lexer.new(source).tokens, tokens
      assert_equal expected.map(&:first), tokens.map(&:first)
    end
  end

  def test_keeps_generated_lexers_in_one_class
    lexer = generate(File.join(ROOT, "examples/json/lexer.flexr"))::JsonExample::Lexer
    scanner = lexer.new("[1, 2]")
    _, calls = materializations { scanner.tokens }

    assert_equal 1, calls
    assert_equal [lexer], ObjectSpace.each_object(lexer.singleton_class).to_a
  end

  def test_replays_invalid_input_through_ruby_for_lexical_errors
    lexer = generate(File.join(ROOT, "examples/json/lexer.flexr"))::JsonExample::Lexer
    input = '{"answer": ?}'
    expected = assert_raises(Flexr::LexError) { lexer.new(input, filename: "invalid.json").tokens }
    actual = assert_raises(Flexr::LexError) { lexer.new(input, filename: "invalid.json").tokens }
    assert_equal [expected.byte_pos, expected.filename, expected.text, expected.continuation],
                 [actual.byte_pos, actual.filename, actual.text, actual.continuation]
  end

  def test_keeps_cursor_and_last_lexeme_after_batch_and_prior_next_token
    klass = generate(File.join(ROOT, "examples/json/lexer.flexr"))::JsonExample::Lexer
    input = " {\n  \"é\": 3\n} \n"
    plain = klass.new(input, filename: "cursor.json")
    Flexr.native = false
    expected = plain.tokens
    Flexr.native = true

    lexer = klass.new(input, filename: "cursor.json")
    tokens, calls = materializations { lexer.tokens }
    assert_equal 1, calls
    assert_equal expected, tokens
    assert_equal plain.byte_pos, lexer.byte_pos
    assert_equal plain.lineno, lexer.lineno
    assert_equal plain.last_location, lexer.last_location
    assert_equal plain.text, lexer.text
    assert_nil lexer.next_token

    partly_read = klass.new(input)
    assert_equal expected.first, partly_read.next_token
    tokens, calls = materializations { partly_read.tokens }
    assert_equal 0, calls
    assert_equal expected.drop(1), tokens

    all_channels = klass.new(input)
    tokens, calls = materializations { all_channels.tokens(channels: :all) }
    assert_equal 0, calls
    assert_equal expected, tokens
  ensure
    Flexr.native = true
  end

  def test_retains_the_last_text_object_and_honors_a_singleton_override
    klass = generate(File.join(ROOT, "examples/json/lexer.flexr"))::JsonExample::Lexer
    lexer = klass.new("[]")
    assert_same lexer.tokens.last.last, lexer.text

    lexer = klass.new("[]")
    calls = 0
    lexer.define_singleton_method(:next_token) do
      calls += 1
      super()
    end
    tokens, batches = materializations { lexer.tokens }
    assert_equal [[:LBRACKET, "["], [:RBRACKET, "]"]], tokens
    assert_equal 0, batches
    assert_equal 3, calls
  end

  def test_warns_once_if_an_out_of_range_float_precedes_a_lexical_error
    previous = $VERBOSE
    klass = generate(File.join(ROOT, "examples/json/lexer.flexr"))::JsonExample::Lexer
    $VERBOSE = true
    _stdout, warning = capture_io do
      assert_raises(Flexr::LexError) { klass.new("1e999999 ?").tokens }
    end
    assert_equal(1, warning.lines.count { |line| line.include?("out of range") })
  ensure
    $VERBOSE = previous
  end

  def test_matches_ruby_on_seeded_json_lexing_inputs
    lexer = generate(File.join(ROOT, "examples/json/lexer.flexr"))::JsonExample::Lexer
    random = Random.new(17)
    pieces = ['{', '}', '[', ']', ',', ':', ' ', "\n", 'null', 'true', 'false', '"é"', '""', '12', '5e9', '-4.5', '?']
    600.times do |index|
      input = if index.even?
        Array.new(random.rand(20)) { pieces.sample(random: random) }.join
      else
        random.bytes(random.rand(30)).force_encoding(Encoding::UTF_8)
      end
      assert_equal outcome(lexer, input, false), outcome(lexer, input, true), input.inspect
    end
  end

  def test_opaque_actions_still_run_once
    Dir.mktmpdir("native-actions-") do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, <<~RUBY_CODE)
        %%
        "a"  COUNT << text; emit :A, COUNT.length
        %%
        class OpaqueLexer < Flexr::Lexer
          COUNT = []
        end
      RUBY_CODE
      lexer = generate(path)::OpaqueLexer
      tokens, calls = materializations { lexer.new("aa").tokens }
      assert_equal [[:A, 1], [:A, 2]], tokens
      assert_equal 0, calls
      assert_equal %w[a a], lexer::COUNT
    end
  end

  private

  def outcome(klass, input, enabled)
    Flexr.native = enabled
    lexer = klass.new(input, filename: "fuzz.json")
    [:tokens, lexer.tokens, lexer.byte_pos, lexer.lineno, lexer.last_location]
  rescue Flexr::LexError => e
    [:error, e.byte_pos, e.filename, e.text, e.continuation]
  ensure
    Flexr.native = true
  end

end
