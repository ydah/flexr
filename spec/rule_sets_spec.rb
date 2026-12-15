# frozen_string_literal: true

module RuleSetFixture
  module Common
    extend Flexr::Rules
    LETTER = /y/
    label = "shared "
    rule(/ +/, channel: :space)
    rule("x", emit: :SHARED_X)
    rule(LETTER, priority: 1) { emit :SHARED_Y, label + text }
  end

  class Lexer < Flexr::Lexer
    token_kind :struct
    rule("x", emit: :FIRST_X)
    rule("y", emit: :FIRST_Y)
    rule("!") { begin_state :inside }
    use Common
    state :inside do
      use RuleSetFixture::Common
    end
  end

  module AnnotatedRules
    extend Flexr::Rules
    TYPES = %i[LONG].freeze
    prefix = "shared "
    rule("ab", emits: TYPES) { emit :LONG, prefix + text }
  end

  class AnnotatedRuleSetLexer < Flexr::Lexer
    TYPES = %i[SHORT].freeze
    use AnnotatedRules
    rule("a", emit: :SHORT)
  end

  module Lookup
    module Common
      extend Flexr::Rules
      rule("x", emit: :ROOT)
    end
    module NamespacedRules
      module Common
        extend Flexr::Rules
        rule("x", emit: :NESTED)
      end
    end
    class NamespacedRules::Lexer < Flexr::Lexer # rubocop:disable Style/ClassAndModuleChildren
      use Common
    end
  end
end

RSpec.describe "reusable lexer rules" do
  it "expands rules in place in the runtime lexer and in its states" do
    lexer = RuleSetFixture::Lexer.new("x y!x y")
    tokens = lexer.tokens(channels: :all).map { |token| [token.type, token.value, token.channel] }

    expect(tokens).to eq([
      [:FIRST_X, "x", :default], [:space, " ", :space], [:SHARED_Y, "shared y", :default],
      [:SHARED_X, "x", :default], [:space, " ", :space], [:SHARED_Y, "shared y", :default]
    ])
  end

  it "uses shared emits annotations for parser expectations" do
    lexer = RuleSetFixture::AnnotatedRuleSetLexer

    expect(lexer.new("ab").next_token(expect: [:SHORT])).to eq([:SHORT, "a"])
    expect(lexer.new("ab").next_token(expect: [:LONG])).to eq([:LONG, "shared ab"])
  end

  it "takes a snapshot at use and requires subclasses to import rules explicitly" do
    rules = Module.new do
      extend Flexr::Rules
      rule("x", emit: :X)
    end
    parent = Class.new(Flexr::Lexer) { use rules }
    rules.rule("y", emit: :Y)
    child = Class.new(parent) { rule("y", emit: :CHILD_Y) }
    explicit = Class.new(parent) { use rules }

    expect(parent.new("x").tokens).to eq([[:X, "x"]])
    expect { parent.new("y").tokens }.to raise_error(Flexr::LexError)
    expect(child.new("y").tokens).to eq([[:CHILD_Y, "y"]])
    expect { child.new("x").tokens }.to raise_error(Flexr::LexError)
    expect(explicit.new("xy").tokens).to eq([[:X, "x"], [:Y, "y"]])
    expect { Class.new(Flexr::Lexer) { use Module.new } }.to raise_error(ArgumentError, /Flexr::Rules/)
  end

  it "uses Ruby's lexical lookup in a qualified lexer declaration" do
    expect(RuleSetFixture::Lookup::NamespacedRules::Lexer.new("x").tokens).to eq([[:ROOT, "x"]])
  end

  it "keeps executable rule sets out of static generation" do
    expect { Flexr::Generator.new(__FILE__).generate }.to raise_error(ArgumentError, /expected a rule file/)
  end
end
