# frozen_string_literal: true

module Flexr
  module DSL
    # Generated lexers install this option directly, so standalone output does
    # not embed this module.
    module BackreferenceExpansion
      def self.validate!(value)
        maximum = Regexp::Parser::MAX_REFERENCE_EXPANSION
        return value if value.is_a?(Integer) && value.between?(1, maximum)

        raise ArgumentError, "max_backreference_expansion must be an Integer from 1 to #{maximum}"
      end

      def option(*values, max_backreference_expansion: nil)
        return super(*values) if max_backreference_expansion.nil?

        limit = BackreferenceExpansion.validate!(max_backreference_expansion)
        super(*values)
        __flexr_mutate! { @__flexr_config.options[:max_backreference_expansion] = limit }
      end
    end

    prepend BackreferenceExpansion
  end
end
