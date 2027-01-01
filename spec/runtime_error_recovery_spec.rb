# frozen_string_literal: true

RSpec.describe "Flexr runtime error recovery" do
  let(:lexer_class) do
    Class.new(Flexr::Lexer) do
      rule(/a/) { emit :A }
    end
  end

  it "halts permanently when on_error returns :halt" do
    errors = []
    lexer = lexer_class.new("?a")
    lexer.on_error = lambda do |error|
      errors << error
      :halt
    end

    expect(lexer.next_token).to be_nil
    expect(lexer.next_token).to be_nil
    expect(lexer.tokens).to eq([])
    expect(errors.length).to eq(1)
  end

  it "continues after on_error returns :skip" do
    lexer = lexer_class.new("?a")
    lexer.on_error = ->(_error) { :skip }

    expect(lexer.tokens).to eq([[:A, "a"]])
  end

  it "raises the lexical error when on_error returns :raise" do
    lexer = lexer_class.new("?a")
    lexer.on_error = ->(_error) { :raise }

    expect { lexer.next_token }.to raise_error(Flexr::LexError)
    expect(lexer.next_token).to eq([:A, "a"])
  end

  it "returns one error token when on_error returns :token" do
    lexer = lexer_class.new("?a", error_mode: :raise)
    lexer.on_error = ->(_error) { :token }

    expect(lexer.tokens).to eq([[:error, "?"], [:A, "a"]])
  end

  it "gives the position of errors that no scan raises" do
    action = Class.new(Flexr::Lexer) { rule("x") { error!("no x") } }
    firstmatch = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule("a") { emit :A }
    end
    layout = Class.new(Flexr::Lexer) do
      indentation newline: :NEWLINE, indent: :INDENT, dedent: :DEDENT
      rule(/\n */) { emit :NEWLINE }
      rule("a") { emit :A }
    end
    {
      [action, "x"] => ["no x", 0], [firstmatch, "aa?"] => ['unexpected byte "?"', 2],
      [layout, "a\n  a\n a"] => ["indentation width 1 does not match any earlier indentation level", 7]
    }.each do |(lexer, input), (message, position)|
      expect { lexer.new(input).tokens }.to raise_error(Flexr::LexError) { |error|
        expect(error.diagnostic.to_h).to include(code: "FLEXR-E000", message: message, location: [position, position])
      }
    end
    expect(Flexr::LexError.new("elsewhere").diagnostic).to be_nil
  end

  it "keeps error_mode :token recovery without a callback" do
    expect(lexer_class.new("?a", error_mode: :token).tokens)
      .to eq([[:error, "?"], [:A, "a"]])
  end

  it "keeps error_mode :panic recovery without a callback" do
    expect(lexer_class.new("?a", error_mode: :panic).tokens).to eq([[:A, "a"]])
  end
end
