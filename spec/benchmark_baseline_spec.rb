# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

RSpec.describe "workload baseline benchmark" do
  it "emits three timed scans after checking the expected token count" do
    Dir.mktmpdir do |directory|
      spec = File.join(directory, "lexer.flexr.rb")
      input = File.join(directory, "input")
      File.write(spec, "class BaselineSpecLexer < Flexr::Lexer; rule(/[a-z]+/, emit: :WORD); end")
      File.write(input, "example")
      arguments = ["--spec", spec, "--input-file", input, "--input-mode", "frozen"]
      command = [RbConfig.ruby, "-Ilib", "benchmark/workload_baseline.rb", "sample", "runtime"]

      output, errors, status = Open3.capture3(*command, "1", *arguments)
      expect(status).to be_success, errors
      samples = JSON.parse(output).fetch("scans")
      expect(samples.size).to eq(3)
      expect(samples).to all(include("tokens" => 1, "elapsed" => be_positive, "allocations" => be_positive))

      output, errors, status = Open3.capture3(*command, "2", *arguments)
      expect(status).not_to be_success
      expect(output).to be_empty
      expect(errors).to include("expected 2 tokens, got 1")
    end
  end
end
