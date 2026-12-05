# frozen_string_literal: true

require "flexr"
require "flexr_native_ext"

module Flexr
  module Native
    class << self
      attr_writer :enabled

      def enabled? = @enabled != false
    end
  end

  def self.native=(enabled)
    raise ArgumentError, "native must be true or false" unless true.equal?(enabled) || false.equal?(enabled)

    Native.enabled = enabled
  end
end

require_relative "native/adapter"
