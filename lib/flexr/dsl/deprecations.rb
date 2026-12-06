# frozen_string_literal: true

module Flexr
  module DSL
    # Opt-in warnings for declarations that flexr 3.0 removes. Standalone
    # artifacts do not embed this file; their DSL calls are already compiled.
    module Deprecations
      LIBRARY = File.expand_path("..", __dir__).freeze
      private_constant :LIBRARY

      def option(*values, **)
        if Warning[:deprecated] && values.any? { |value| value.respond_to?(:to_sym) && value.to_sym == :experimental }
          site = caller_locations.find { |frame| !frame.path.start_with?(LIBRARY, "<internal:") }
          location = "#{site.path}:#{site.lineno}: " if site
          warn("#{location}warning: flexr: option :experimental is deprecated and will be removed in flexr 3.0; delete it",
               category: :deprecated)
        end
        super
      end
    end

    prepend Deprecations
  end
end
