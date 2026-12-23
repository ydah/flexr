# frozen_string_literal: true

module Flexr
  module Runtime
    Location = Data.define(:filename, :byte_begin, :byte_end, :line_begin, :column_begin, :line_end, :column_end) do
      include Record

      class << self
        alias_method :__flexr_build, :new
        prepend Record::Construction

        def new(*values, **fields)
          filename = fields[:filename]
          fields = fields.merge(filename: -filename) if filename.is_a?(String)
          __flexr_build(*values, **fields)
        end
      end

      def with(**changes)
        changes.empty? ? self : self.class.new(**to_h, **changes)
      end
    end
  end
end
