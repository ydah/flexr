# frozen_string_literal: true

require_relative "firstmatch"
require_relative "interpreter"
require_relative "recognizer"
require_relative "tagged_trailing"
require_relative "last_acceptance"
require_relative "shortest_match"
require_relative "specialized_scanners"

Flexr::Runtime::Interpreter.prepend(Flexr::Runtime::TokenFilters::Scanning)
