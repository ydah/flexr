# frozen_string_literal: true

module Flexr
  # Include in a Racc parser class to request tokens for its current LR state.
  # This file loads nothing else, so a standalone lexer can use it.
  module RaccIntegration
    EOF = [false, "$end"].freeze

    # Racc's C core keeps the state stack private. The Ruby core keeps it in
    # @racc_state, so parse with the Ruby core to read the current state.
    def do_parse
      _racc_do_parse_rb(_racc_setup, false)
    end

    def racc_parser_state
      stack = @racc_state if instance_variable_defined?(:@racc_state)
      raise "Racc parser state is unavailable outside do_parse" unless stack&.last

      stack.last
    end

    def next_token_from(lexer)
      token = lexer.next_token(parser_state: racc_parser_state)
      return EOF unless token

      kind, value = token.is_a?(Array) ? token : [token.type, token]
      [racc_token_kind(kind), value]
    end

    private

    def racc_token_kind(kind)
      kinds = (@__flexr_racc_kinds ||= {})
      kinds.fetch(kind) do
        table = self.class::Racc_arg.fetch(10)
        name = kind.is_a?(Symbol) && !table.key?(kind) ? kind.name : kind
        kinds[kind] = table.key?(name) ? name : kind
      end
    end
  end
end
