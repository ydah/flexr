# frozen_string_literal: true

require "json"
require "stringio"

RSpec.describe "emit shorthand advice" do
  it "does not suggest Ruby DSL syntax for rule files" do
    source = <<~RUBY
      %%
      "a"  emit :A
      "b"  emit(:B, text)
      "c"  emit(:C, text.upcase)
      "d"  skip
      "e"  puts(text); emit :E
      "f"  [emits: [:F, :G]] emit :F
      %%
      class EmitAdviceLexer < Flexr::Lexer
      end
    RUBY
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.binwrite(path, source)
      output = StringIO.new
      errors = StringIO.new
      status = Flexr::CLI.run(["check", path, "--format", "json", "--warn", "all", "--warn-as-error"], out: output, err: errors)
      expect(status).to eq(0), errors.string
      hints = JSON.parse(output.string).select { |item| item.fetch("code") == "FLEXR-I004" }
      expect(hints).to be_empty
    end
  end
end
