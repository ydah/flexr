# frozen_string_literal: true

require "monitor"
Object.autoload :JSON, "json"
require_relative "../version"
require_relative "../configuration"
require_relative "../ir"
require_relative "../unicode/version"
require_relative "../automaton/types"
require_relative "../automaton/end_context"
require_relative "../automaton/dfa"

module Flexr
  module Runtime
    # Only the packaged runtime has a batch scanner that can bypass these callbacks.
    BATCH_HOOK_NAMES = %i[next_token execute text emit finalize_more eof? update_position valid_utf8_at? byte_pos
                          scan_steps_guarded? advance_location! last_location location_after display_length location_value].freeze
    private_constant :BATCH_HOOK_NAMES
  end
end

require_relative "core"
require_relative "../dsl"
require_relative "../dsl/shortest_states"
require_relative "../dsl/backreference_expansion"
require_relative "../lexer"
require_relative "../rules"
require_relative "../generated"
require_relative "../generated/regexp_extensions"
