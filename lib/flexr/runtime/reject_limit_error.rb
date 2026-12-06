# frozen_string_literal: true

module Flexr
  module Runtime
    class RejectError < LexError
      CODE = "FLEXR-E013"

      attr_reader :code

      def initialize(message, help:, filename: nil, byte_pos: nil, line: nil, text: nil)
        @code = CODE
        diagnostic = Diagnostics.error(CODE, message, location: byte_pos && [byte_pos, byte_pos], help: help)
        super(message, filename: filename, byte_pos: byte_pos, line: line, text: text, diagnostic: diagnostic)
      end
    end

    class RejectLimitError < ResourceLimitError
      def initialize(limit:, **context)
        super("FLEXR-E013", "reject! candidates exceed max_reject_candidates (#{limit})",
              help: "raise max_reject_candidates or reject shorter matches", **context)
      end
    end
  end

  # reject! ran after the action changed the lexer, or the action changed the
  # lexer while reject! was abandoning it. The change is already visible, so
  # no other candidate runs.
  class RejectAfterEffectError < Runtime::RejectError
    attr_reader :effect

    def initialize(effect, after_reject: false, **context)
      @effect = effect
      message = after_reject ? "#{effect} after reject!" : "reject! after #{effect}"
      super(message, help: "call reject! before the action emits a token, changes state, adjusts the match, " \
                           "switches input, or delegates", **context)
    end
  end
end
