# frozen_string_literal: true

require_relative "runtime" unless defined?(Flexr::Lexer)

module Flexr
  Options = Struct.new(
    :backend, :token_kind, :accel, :standalone, :eval_mode, :table_compression, :target_ruby,
    :table_format, :max_dfa_states, :warn_level, :warn_as_error, :color, :format, :overrides, :grammar, :target,
    :dry_run, :import_format, :lrama_grammar, :racc_grammar, :rbs, :profile, :portable, :isolate_runtime, :recognizer, :ruby_regexp,
    keyword_init: true
  ) do
    def self.default
      new(backend: :table, token_kind: :array, accel: :auto, standalone: false,
          eval_mode: false, table_compression: :rows, table_format: :packed,
          max_dfa_states: 100_000, warn_level: :default, warn_as_error: false,
          color: :auto, format: :human, overrides: {})
    end

    def set(name, value)
      self[name] = value
      self.overrides ||= {}
      overrides[name] = value
    end

    def validate!
      validate_value!(backend, Configuration::BACKENDS, :backend)
      validate_value!(token_kind, Configuration::TOKEN_KINDS, :token_kind)
      validate_value!(accel, Configuration::ACCELERATORS, :accel)
      validate_value!(table_compression, %i[none rows full], :table_compression)
      validate_value!(table_format, %i[literal packed], :table_format)
      validate_value!(warn_level, %i[all default none], :warn_level)
      validate_value!(color, %i[auto always never], :color)
      validate_value!(format, %i[human json lrama markdown], :format)
      raise ArgumentError, "unsupported import format: #{import_format.inspect}" unless
        import_format.nil? || import_format == :oedipus_lex
      raise ArgumentError, "unsupported target: #{target.inspect}" unless target.nil? || %w[3.0 js].include?(target)
      raise ArgumentError, "--target js requires static generation; remove --eval" if target == "js" && eval_mode
      raise ArgumentError, "--target requires static check; remove --eval" if target && eval_mode
      raise ArgumentError, "--portable requires static check; remove --eval" if portable && eval_mode
      raise ArgumentError, "unsupported max_dfa_states: #{max_dfa_states.inspect}" unless max_dfa_states.is_a?(Integer) && max_dfa_states.positive?
      self
    end

    def generator_options
      (overrides || {}).merge(warn_as_error: warn_as_error, color: color)
    end

    private

    def validate_value!(value, allowed, name)
      return if allowed.include?(value)

      raise ArgumentError, "unsupported #{name}: #{value.inspect}"
    end
  end
end
