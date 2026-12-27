# frozen_string_literal: true

module Flexr
  module Runtime
    # A batch bypasses these callbacks. Standalone lexers embed this file only with a batch.
    BATCH_HOOK_NAMES = %i[next_token execute text emit finalize_more eof? update_position valid_utf8_at? byte_pos
                          scan_steps_guarded? advance_location! last_location location_after display_length location_value].freeze
    private_constant :BATCH_HOOK_NAMES
  end
end
