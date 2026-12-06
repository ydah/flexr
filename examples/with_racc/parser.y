class WithRacc::CalculatorParser
  token INTEGER PLUS MINUS
rule
  expression
    : INTEGER                  { result = Integer(val[0]) }
    | expression PLUS INTEGER  { result = val[0] + Integer(val[2]) }
    | expression MINUS INTEGER { result = val[0] - Integer(val[2]) }
end

---- header
require "flexr/racc_integration"

---- inner
include Flexr::RaccIntegration

def parse(lexer)
  @lexer = lexer
  do_parse
end

def next_token
  next_token_from(@lexer)
end
