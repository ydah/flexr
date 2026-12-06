# frozen_string_literal: true

module Flexr
  module Runtime
    class RejectLimitError < ResourceLimitError
      def initialize(limit:, **context)
        super("FLEXR-E013", "reject! candidates exceed max_reject_candidates (#{limit})",
              help: "raise max_reject_candidates or reject shorter matches", **context)
      end
    end
  end
end
