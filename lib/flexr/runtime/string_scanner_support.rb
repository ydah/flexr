# frozen_string_literal: true

begin
  require "strscan"
rescue LoadError
  # Continue using Ruby regexp acceleration without StringScanner.
end

module Flexr
  module Runtime
    module StringScannerSupport
      def self.available?
        defined?(::StringScanner)
      end
    end
  end
end
