# frozen_string_literal: true

module Flexr
  module Runtime
    EMPTY_TRIVIA = [].freeze

    Token = Data.define(:type, :value, :location) do
      include Record

      # For subclasses that pass all members, without the one that fills them in.
      alias_method :__flexr_initialize, :initialize
      private :__flexr_initialize

      class << self
        alias_method :__flexr_build, :new
        prepend Record::Construction
      end

      def channel = :default

      def leading_trivia = EMPTY_TRIVIA
    end
  end
end
