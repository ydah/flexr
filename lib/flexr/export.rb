# frozen_string_literal: true

module Flexr
  # Exporters that translate a statically read specification to another highlighter's format.
  # Every target proves that its engine selects the same rules and match lengths, or reports why it cannot.
  module Export
    TARGETS = { "rouge" => %w[rouge Rouge], "textmate" => %w[textmate TextMate], "monarch" => %w[monarch Monarch] }.freeze
    private_constant :TARGETS

    module_function

    def names = TARGETS.keys

    def target(name)
      file, constant = TARGETS[name.to_s]
      unless file
        expected = "#{names[0...-1].join(', ')}, or #{names.last}"
        raise ArgumentError, "unsupported export format: #{name.to_s.inspect} (expected #{expected})"
      end

      require_relative "export/#{file}"
      const_get(constant, false)
    end
  end
end
