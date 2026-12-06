# frozen_string_literal: true

require "flexr"

module WithRacc
  class RaccLexer < Flexr::Lexer
    emits :INTEGER, :PLUS, :MINUS

    rule(/[ \t\r\n]+/, skip: true)
    # A leading minus is part of a number only where the parser expects an
    # operand. Generate with --racc-grammar to apply that parser context.
    rule(/-?[0-9]+/, emit: :INTEGER)
    rule(/\+/, emit: :PLUS)
    rule(/-/, emit: :MINUS)
  end
end
