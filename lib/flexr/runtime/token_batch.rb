# frozen_string_literal: true

module Flexr
  module Runtime
    module TokenBatch
      STRING_METHODS = %i[byteslice getbyte to_f to_i].freeze
      private_constant :STRING_METHODS

      def tokens(channels: :default)
        batch = __flexr_generated_token_batch if channels == :default && defined?(__flexr_generated_token_batch)
        batch || super
      end

      def self.default_hooks?(lexer)
        return false unless defined?(BATCH_HOOK_SOURCES)

        # Calling singleton_class would give every lexer its own class and defeat YJIT's inline caches.
        # Private singleton methods that matter fail the owner checks below.
        return false unless lexer.singleton_methods.empty? && Boundary.standard_lexer?(lexer.class)
        buffer = lexer.buffer
        return false unless buffer.instance_of?(Buffer) && buffer.method(:byteslice).source_location == BUFFER_BYTESLICE
        return false unless Array.instance_method(:<<).source_location.nil?
        integer_conversion = Integer.instance_method(:to_f)
        return false unless integer_conversion.owner.equal?(Integer) && integer_conversion.source_location.nil?
        return false unless STRING_METHODS.all? do |name|
          method = String.instance_method(name)
          method.owner.equal?(String) && method.source_location.nil?
        end

        # Batches keep to the default channel, leave out actions that could reject, and generated ones report their end to
        # the left context themselves.
        passing = []
        passing << Lookbehind if defined?(Lookbehind)
        passing << Channels if defined?(Channels)
        passing << Reject if defined?(Reject)
        passing << Keywords::Emission if defined?(Keywords::Emission) && !lexer.class.__flexr_config.options[:keyword_tables]
        # Only generated batches choose rules by the previous token.
        passing << TokenFilters if lexer.class.__flexr_token_filters && lexer.class.private_method_defined?(:__flexr_generated_token_batch)
        BATCH_HOOK_SOURCES.all? do |name, source|
          method = lexer.method(name)
          method = method.super_method while passing.include?(method.owner)
          method.owner.equal?(Runtime) && method.source_location == source
        end
      end
    end

    prepend TokenBatch
  end
end
