# frozen_string_literal: true

# Usage: ruby -Ilib examples/with_racc/calculator.rb BUILD_DIR EXPRESSION
# BUILD_DIR holds lexer.rb from `flexr generate --racc-grammar` and parser.rb
# from `racc`. See examples/with_racc/README.md.
abort "Usage: ruby calculator.rb BUILD_DIR EXPRESSION" unless ARGV.length == 2

build = File.expand_path(ARGV.fetch(0))
require File.join(build, "lexer")
require File.join(build, "parser")

begin
  puts WithRacc::CalculatorParser.new.parse(WithRacc::RaccLexer.new(ARGV.fetch(1)))
rescue Racc::ParseError, Flexr::LexError => e
  abort e.message
end
