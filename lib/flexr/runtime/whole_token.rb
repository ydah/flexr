# frozen_string_literal: true

module Flexr
  module Runtime
    VERIFIED_OFFLOAD = true

    def __flexr_whole_token_match(plans, position)
      return unless plans && !scan_steps_guarded? && !token_limit_required?
      return unless defined?(::StringScanner) || (defined?(StringScannerSupport) && StringScannerSupport.available?)

      source = @buffer.stable_source
      return unless source&.frozen?

      byte = source.getbyte(position)
      plan = plans[byte] if byte
      return unless plan

      scanner = if plan.regexp.encoding == Encoding::UTF_8
        return unless @valid_utf8_input

        @__flexr_whole_utf8_scanner ||= ::StringScanner.new(
          source.encoding == Encoding::UTF_8 ? source : source.dup.force_encoding(Encoding::UTF_8).freeze
        )
      else
        @__flexr_whole_scanner ||= ::StringScanner.new(source)
      end
      scanner.pos = position
      length = scanner.skip(plan.regexp)
      return unless length

      match = @__flexr_whole_match ||= Runtime::Match.new
      match.rule = self.class.__flexr_rules.fetch(plan.rule_index)
      match.start_pos = position
      match.end_pos = position + length
      match.total_end_pos = match.end_pos
      match
    rescue ArgumentError
      nil
    rescue StandardError => e
      raise unless defined?(::Regexp::TimeoutError) && e.is_a?(::Regexp::TimeoutError) &&
        plan&.regexp&.encoding == Encoding::UTF_8

      nil
    end
  end
end
