# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe "Racc calculator example" do
  root = File.expand_path("..", __dir__)

  before do
    require "racc/static"
  rescue LoadError
    skip "Racc is needed to build the example parser"
  end

  def run!(*command)
    output, error, status = Open3.capture3(*command, chdir: File.expand_path("..", __dir__))
    expect(status).to be_success, "#{command.join(' ')}\n#{error}"
    output
  end

  it "evaluates binary and negative operands through the flexr and racc commands" do
    Dir.mktmpdir("flexr-racc-example-") do |build|
      run!(RbConfig.ruby, "-Ilib", "exe/flexr", "generate", "examples/with_racc/lexer.flexr.rb",
           "--racc-grammar", "examples/with_racc/parser.y",
           "-o", File.join(build, "lexer.rb"), "--rbs", File.join(build, "lexer.rbs"))
      run!(RbConfig.ruby, Gem.bin_path("racc", "racc"), "-o", File.join(build, "parser.rb"), "examples/with_racc/parser.y")

      results = ["12 - -3 + 4-1", "-2-2"].map do |expression|
        run!(RbConfig.ruby, "-Ilib", "examples/with_racc/calculator.rb", build, expression).strip
      end
      expect(results).to eq(%w[18 -4])
      expect(File.read(File.join(build, "lexer.rbs"))).to include("type token_type = :INTEGER | :PLUS | :MINUS\n")
    end
  end

  it "documents the commands it runs" do
    readme = File.read(File.join(root, "examples/with_racc/README.md"))

    expect(readme).to include("--racc-grammar examples/with_racc/parser.y", "racc -o tmp/with_racc/parser.rb",
                              "calculator.rb tmp/with_racc '12 - -3 + 4-1'", "The calculator prints `18`.")
  end
end
