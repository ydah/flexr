# frozen_string_literal: true

require "objspace"

RSpec.describe Flexr::Runtime::Location do
  def lexer_class(eager: false)
    Class.new(Flexr::Lexer) do
      token_kind :struct
      option :eager_columns if eager
      rule(/./) { emit :CHAR }
    end
  end

  it "defers column computation by default" do
    location = lexer_class.new("あ").next_token.location

    expect(location.deconstruct_keys(nil)[:column_begin]).to be_nil
    expect(location.column_begin).to eq(1)
    expect(location.column_end).to eq(2)
    expect(location.deconstruct_keys(nil)[:column_begin]).to be_nil
  end

  it "computes columns eagerly when requested" do
    location = lexer_class(eager: true).new("あ").next_token.location

    expect(location[:column_begin]).to eq(1)
    expect(location[:column_end]).to eq(2)
  end

  it "does not retain the lexer through a lazy location" do
    lexer = lexer_class.new("あ")
    location = lexer.next_token.location

    expect(ObjectSpace.reachable_objects_from(location)).not_to include(lexer)
    expect(location.instance_variable_get(:@column_values)).to eq([1, 2])
  end

  it "shares one frozen copy of a mutable filename across locations" do
    filename = +"input.rb"
    lexer = lexer_class.new("ab", filename: filename)
    first = lexer.next_token.location
    second = lexer.next_token.location
    filename << ".bak"

    expect(first.filename).to eq("input.rb").and be_frozen
    expect(second.filename).to equal(first.filename)
  end

  it "ends a token that consumes a newline at the start of the next line" do
    klass = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/[a-z]+/, emit: :WORD)
      rule(/![a-z]*\n/, emit: :LINE)
      rule(/\n/, skip: true)
    end
    lexer = klass.new("ab\n!c\nd")
    locations = Array.new(3) { lexer.next_token.location.then { |l| [l.line_begin, l.column_begin, l.line_end, l.column_end] } }

    expect(locations).to eq([[1, 1, 1, 3], [2, 1, 3, 1], [3, 1, 3, 2]])
  end

  it "tracks lines across ASCII tokens after seeking backward" do
    klass = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/[a-z]+/, emit: :WORD)
      rule(/"[^"]*"/, emit: :STRING)
      rule(/[ \n]+/, skip: true)
    end
    input = "ab\ncd \"e\n\nf\" g\n\nh"
    scan = lambda do |lexer|
      Array.new(5) { lexer.next_token.location.then { |l| [l.line_begin, l.column_begin, l.line_end, l.column_end] } }
    end
    expected = scan.call(klass.new(+input, freeze_input: false))
    lexer = klass.new(input)

    expect(scan.call(lexer)).to eq(expected)
    expect(expected.last).to eq([6, 1, 6, 2])
    lexer.seek(0)
    expect(scan.call(lexer)).to eq(expected)
  end

  it "spans the complete token assembled with more" do
    lexer_class = Class.new(Flexr::Lexer) do
      token_kind :struct
      rule(/</) do
        more
        skip
      end
      rule(/[^>]+/) do
        more
        skip
      end
      rule(/>/) { emit :TEXT, text }
    end

    token = lexer_class.new("<ab>").next_token

    expect(token.value).to eq("<ab>")
    expect(token.location.to_h).to include(
      byte_begin: 0, byte_end: 4, line_begin: 1, line_end: 1
    )
    expect([token.location.column_begin, token.location.column_end]).to eq([1, 5])
  end

  it "tracks columns without rescanning a long input prefix" do
    input = "a" * 2_000
    lexer = lexer_class.new(input, retain_input: false)
    original_byteslice = lexer.buffer.method(:byteslice)
    sliced_bytes = 0
    lexer.buffer.define_singleton_method(:byteslice) do |*arguments|
      original_byteslice.call(*arguments).tap { |slice| sliced_bytes += slice.to_s.bytesize }
    end

    tokens = lexer.tokens

    expect(tokens.last.location.column_end).to eq(2_001)
    expect(sliced_bytes).to be < input.bytesize * 8
    expect(lexer.buffer.base_offset).to eq(input.bytesize)
  end
end
