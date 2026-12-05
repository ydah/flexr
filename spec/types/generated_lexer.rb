# frozen_string_literal: true

# Steep checks this file against spec/types/generated/json_lexer.rbs, which
# `flexr generate --rbs` writes from examples/json/lexer.flexr.rb.
require_relative "../../examples/json/lexer.flexr"

lexer = JsonExample::Lexer.new('{"answer": [42, true]}')
# @type var structural: Array[JsonExample::Lexer::token_type]
structural = []
while (token = lexer.next_token(expect: %i[LBRACE RBRACE LBRACKET RBRACKET COLON COMMA STRING]))
  structural << token[0]
end

# @type var kind: JsonExample::Lexer::token_type
kind = JsonExample::Lexer.new("null").tokens.fetch(0)[0]
scalar = case kind
         when :STRING, :NUMBER, :TRUE, :FALSE, :NULL then true
         else false
         end

# @type var racc_kind: JsonExample::Lexer::token_type | false
racc_kind = JsonExample::Lexer.new("[]").racc_next_token[0]

JsonExample::Lexer.new("[1]").each_token do |token_kind, _value|
  # @type var each_kind: JsonExample::Lexer::token_type
  each_kind = token_kind
  each_kind
end

[structural, scalar, racc_kind]
