# frozen_string_literal: true

require "flexr"

# spec/fixtures/schema2_artifact.rb was generated from this file by flexr 2.3.0.
class Schema2ArtifactFixture < Flexr::Lexer
  rule("if", channel: :comment, emit: :IF)
  rule(/[a-z]+/, emit: :WORD)
  rule(/\s+/, skip: true)
end
