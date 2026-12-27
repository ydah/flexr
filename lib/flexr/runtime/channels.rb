# frozen_string_literal: true

module Flexr
  module Runtime
    class ChannelToken < Token
      attr_reader :channel, :leading_trivia

      def initialize(type:, value:, location:, channel: :default, leading_trivia: EMPTY_TRIVIA) # rubocop:disable Lint/MissingSuper -- super would fill in members
        @channel = channel
        @leading_trivia = leading_trivia.freeze
        __flexr_initialize(type: type, value: value, location: location)
      end

      def with(**changes)
        return self if changes.empty?

        self.class.new(**to_h, channel: channel, leading_trivia: leading_trivia, **changes)
      end

      # Marshal cannot restore instance variables of a frozen record.
      def _dump(level) = Marshal.dump([to_h, channel, leading_trivia], level)

      def self._load(data)
        members, channel, leading_trivia = Marshal.load(data) # rubocop:disable Security/MarshalLoad -- only Marshal.load calls this
        new(**members, channel: channel, leading_trivia: leading_trivia)
      end
    end

    module Channels
      def tokens(channels: :default)
        previous = @__flexr_all_channels
        @__flexr_all_channels = channels == :all
        super
      ensure
        @__flexr_all_channels = previous
      end

      def next_token(...)
        while true # rubocop:disable Style/InfiniteLoop -- the block of loop costs about 60 ns per token
          @__flexr_token_channel = nil
          @__flexr_recovery_token = nil
          token = super
          unless token
            @__flexr_leading_trivia = nil
            return
          end

          if @__flexr_token_channel
            if @token_kind == :struct
              token = ChannelToken.__flexr_build(type: token.type, value: token.value, location: token.location, channel: @__flexr_token_channel) unless
                token.channel == @__flexr_token_channel
              # An emitted token that a later skip dropped has frozen the array.
              @__flexr_leading_trivia = [*@__flexr_leading_trivia] if @__flexr_leading_trivia.nil? || @__flexr_leading_trivia.frozen?
              @__flexr_leading_trivia << token
            end
            return token if @__flexr_all_channels
          else
            return token unless @__flexr_leading_trivia

            trivia = @__flexr_leading_trivia
            @__flexr_leading_trivia = nil
            return token if token.leading_trivia.equal?(trivia)

            return ChannelToken.__flexr_build(type: token.type, value: token.value, location: token.location,
                                              leading_trivia: trivia + token.leading_trivia)
          end
        end
      end

      # Builds most tokens with their channel or trivia at once. next_token completes the others: errors have no channel,
      # delegated tokens can come before the token of a rule with captures, and Reject records that an action emitted.
      def emit(type, value = text)
        return super if @token_kind != :struct || type == :error || @capture_match || @__flexr_reject_attempt

        channel = @active_rule&.channel
        trivia = @__flexr_leading_trivia unless channel
        return super unless channel || trivia

        @pending = ChannelToken.__flexr_build(type: type, value: value, location: last_location, channel: channel || :default,
                                              leading_trivia: trivia || EMPTY_TRIVIA)
      end

      def error!(message)
        result = super
        @__flexr_recovery_token = @pending
        result
      end

      private

      def execute(rule)
        super
        rule = @active_rule || rule # reject! may have selected another rule.
        @__flexr_token_channel = rule.channel unless @pending.equal?(@__flexr_recovery_token)
      end
    end
  end
end
