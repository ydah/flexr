# frozen_string_literal: true

module Flexr
  module Runtime
    module TokenBatch
      HOOKS = %i[next_token execute text emit finalize_more eof? update_position valid_utf8_at? byte_pos
                 scan_steps_guarded? advance_location! location_after display_length location_value].to_h do |name|
        [name, Runtime.instance_method(name).source_location.map(&:freeze).freeze]
      end.freeze

      BUFFER_BYTESLICE = Buffer.instance_method(:byteslice).source_location.map(&:freeze).freeze
      STRING_METHODS = %i[byteslice getbyte to_f to_i].freeze
      private_constant :HOOKS, :BUFFER_BYTESLICE, :STRING_METHODS

      def tokens(channels: :default)
        if channels == :default && defined?(__flexr_generated_token_batch)
          batch = __flexr_generated_token_batch
          return batch if batch
        end

        super
      end

      def self.default_hooks?(lexer)
        singleton = lexer.singleton_class
        return false unless singleton.ancestors[1].equal?(lexer.class) && singleton.instance_methods(false).empty? &&
          singleton.private_instance_methods(false).empty? && Boundary.standard_lexer?(lexer.class)
        buffer = lexer.buffer
        return false unless buffer.instance_of?(Buffer) && buffer.method(:byteslice).source_location == BUFFER_BYTESLICE
        return false unless Array.instance_method(:<<).source_location.nil?
        integer_conversion = Integer.instance_method(:to_f)
        return false unless integer_conversion.owner.equal?(Integer) && integer_conversion.source_location.nil?
        return false unless STRING_METHODS.all? do |name|
          method = String.instance_method(name)
          method.owner.equal?(String) && method.source_location.nil?
        end

        HOOKS.all? do |name, source|
          method = lexer.method(name)
          method.owner.equal?(Runtime) && method.source_location == source
        end
      end
    end

    prepend TokenBatch
  end
end
