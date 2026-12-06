# frozen_string_literal: true

require_relative "firstmatch"
require_relative "interpreter"
require_relative "recognizer"
require_relative "tagged_trailing"
require_relative "shortest_match"

Flexr::Runtime::Interpreter.prepend(Flexr::Runtime::TokenFilters::Scanning)
