# frozen_string_literal: true

require_relative "generated_runtime"
require_relative "runtime/lazy_compilation"
Flexr::Runtime.const_get(:Buffer)
require_relative "runtime/checkpoint"
require_relative "runtime/delegation"
require_relative "runtime/delimiters"
require_relative "runtime/input_stack"
require_relative "runtime/action_methods"
require_relative "runtime/token_filters"
require_relative "runtime/reject"
require_relative "runtime/string_scanner_support"
require_relative "automaton/lookahead"
require_relative "runtime/lookbehind"
require_relative "generated/tagged_capture_programs"
