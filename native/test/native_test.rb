# frozen_string_literal: true

require "minitest/autorun"
require "flexr/native"

class NativeTableTest < Minitest::Test
  def table(states = 3, classes = 3, start = 0, byte_classes: nil, transitions: nil, winners: nil)
    byte_classes ||= Array.new(256, 0).tap { |bytes| bytes[97] = 1; bytes[98] = 2 }.pack("L<*")
    transitions ||= [-1, 1, -1, -1, 1, 2, -1, -1, -1].pack("L<*")
    winners ||= [-1, 2, 7].pack("L<*")
    Flexr::Native::Table.new(states, classes, start, byte_classes, transitions, winners)
  end

  def test_uses_the_last_accepting_state
    dfa = table
    assert dfa.frozen?
    assert_equal((4 << 32) | 7, dfa.scan("aaab!".freeze, 0))
    assert_equal((2 << 32) | 2, dfa.scan("!a!".freeze, 1))
    assert_nil dfa.scan("aaab!".freeze, 4)
    assert_nil dfa.scan("aaab!".freeze, 5)
  end

  def test_validates_dimensions_and_table_entries
    assert_raises(ArgumentError) { table(0) }
    assert_raises(ArgumentError) { table(3, 257) }
    assert_raises(ArgumentError) { table(3, 3, 3) }
    assert_raises(ArgumentError) { table(3, 3, -1) }
    assert_raises(RangeError) { table(1 << 128) }
    assert_raises(ArgumentError) { table(3, 3, 0, byte_classes: "".b) }
    assert_raises(ArgumentError) { table(3, 3, 0, byte_classes: Array.new(256, 3).pack("L<*")) }
    assert_raises(ArgumentError) { table(3, 3, 0, transitions: Array.new(9, 3).pack("L<*")) }
    assert_raises(ArgumentError) { table(3, 3, 0, winners: "".b) }
  end

  def test_rejects_invalid_cursor_boundaries
    dfa = table
    assert_raises(ArgumentError) { dfa.scan("aaaa".freeze, -1) }
    assert_raises(ArgumentError) { dfa.scan("a".freeze, 2) }
    assert_raises(TypeError) { dfa.scan("aaaa".freeze, 0.5) }
    assert_raises(TypeError) { dfa.scan(Object.new, 0) }
    assert_raises(ArgumentError) { Flexr::Native::Table.allocate.scan("a".freeze, 0) }
  end

  def test_matches_a_ruby_dfa_on_seeded_byte_inputs
    random = Random.new(17)
    64.times do
      states = random.rand(1..8)
      classes = random.rand(1..8)
      mapping = Array.new(256) { random.rand(classes) }
      edges = Array.new(states * classes) { random.rand(-1...states) }
      winners = Array.new(states) { random.rand(-1..15) }
      native = table(states, classes, 0, byte_classes: mapping.pack("L<*"),
                     transitions: edges.pack("L<*"), winners: winners.pack("L<*"))
      64.times do
        input = random.bytes(random.rand(128)).freeze
        offset = random.rand(0..input.bytesize)
        state = 0
        expected = nil
        offset.upto(input.bytesize - 1) do |cursor|
          state = edges[(state * classes) + mapping[input.getbyte(cursor)]]
          break if state.negative?

          label = winners[state]
          expected = ((cursor + 1) << 32) | label unless label.negative?
        end
        actual = native.scan(input, offset)
        expected.nil? ? assert_nil(actual) : assert_equal(expected, actual)
      end

      invalid = edges.dup
      invalid[random.rand(invalid.size)] = states + random.rand(1..32)
      assert_raises(ArgumentError) do
        table(states, classes, 0, byte_classes: mapping.pack("L<*"),
              transitions: invalid.pack("L<*"), winners: winners.pack("L<*"))
      end
    end
  end

  def test_validates_batch_program_shape
    dfa = table
    assert_raises(ArgumentError) { dfa.materialize("a".freeze, [[5, :BAD, nil]]) }
    assert_raises(ArgumentError) { dfa.materialize("a".freeze, [[1, "BAD", nil]]) }
    assert_raises(ArgumentError) { dfa.materialize("a".freeze, [[1, :BAD]]) }
    assert_raises(ArgumentError) { dfa.materialize(+"a", []) }
    assert_nil dfa.materialize("aaab".freeze, [[0, nil, nil]])
  end

  def test_materializes_float_values_with_rubys_conversion_rules
    dfa = table(2, 1, 0, byte_classes: Array.new(256, 0).pack("L<*"), transitions: [1, 1].pack("L<*"),
                winners: [-1, 0].pack("L<*"))
    program = [[3, :NUMBER, nil]]
    samples = ["42", "-0", "+3.5e-2", " 1_2.5 ", "7\0.5".b, "−42", "9" * 80]
    samples.each do |sample|
      token = dfa.materialize(sample.freeze, program).first.first
      assert_equal [sample.to_f].pack("G"), [token.last].pack("G")
    end

    utf16 = "12".encode(Encoding::UTF_16LE).freeze
    expected = assert_raises(Encoding::CompatibilityError) { utf16.to_f }
    actual = assert_raises(Encoding::CompatibilityError) { dfa.materialize(utf16, program) }
    assert_equal expected.message, actual.message
  end

  def test_shares_the_frozen_table_across_ractors
    skip unless defined?(Ractor) && Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("4.0.6")

    dfa = table
    assert Ractor.shareable?(dfa)
    assert_equal((3 << 32) | 7, Ractor.new(dfa) { |scanner| scanner.scan("aab".freeze, 0) }.value)
  end
end
