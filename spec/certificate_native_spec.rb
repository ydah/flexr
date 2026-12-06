# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"

# Runs only when a subprocess can load the optional flexr-native extension,
# for example with its lib and build directories on RUBYLIB.
native_available = begin
  _, _, status = Open3.capture3(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", 'require "flexr/native"')
  status.success?
end

RSpec.describe "flexr certify --native", skip: (native_available ? false : "flexr-native is not loadable") do
  it "records parity with the native scanner and replays it" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr.rb", <<~RUBY)
          require 'flexr/native'
          class Mini < Flexr::Lexer
            rule(/[a-z]+/, emit: :WORD)
            rule(/[0-9]+/) { emit :NUM, text.to_i }
            rule(/ +/)
          end
        RUBY
        Flexr::Generator.new("mini.flexr.rb", output: "mini.rb").generate
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify mini.flexr.rb --artifact mini.rb -o plain.json], err: err)).to eq(0), err.string
        plain = JSON.parse(File.binread("plain.json"))
        expect(plain).to include("schema" => 1)
        expect(plain.fetch("parity")).not_to have_key("native")

        args = %w[certify mini.flexr.rb --artifact mini.rb --native -o cert.json]
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        first = File.binread("cert.json")
        report = JSON.parse(first)
        expect(report.keys.first(6)).to eq(%w[schema spec artifact certify_arguments generator_arguments generator_inputs])
        expect(report).to include("schema" => 3, "certify_arguments" => ["--native"], "generator_arguments" => [],
                                  "generator_inputs" => [])
        expect(report.except(*%w[schema certify_arguments generator_arguments generator_inputs parity]))
          .to eq(plain.except("schema", "parity"))
        parity = report.fetch("parity")
        expect(parity).to include("modes" => %w[runtime generated standalone native], "mismatches" => [])
        native = parity.fetch("native")
        expect(native.fetch("scanned")).to be_positive
        expect(native.fetch("scanned") + native.fetch("fallback")).to eq(parity.fetch("compared"))
        expect(native.fetch("calls")).to be >= native.fetch("scanned")

        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        expect(File.binread("cert.json")).to eq(first)
        expect(Flexr::CLI.run(%w[certify --verify cert.json], out: StringIO.new, err: err)).to eq(0), err.string
        report["parity"]["native"]["calls"] += 1
        File.write("forged.json", JSON.generate(report))
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify --verify forged.json], err: err)).to eq(1)
        expect(err.string).to include("certificate does not match")

        Flexr::Generator.new("mini.flexr.rb", output: "direct.rb", options: { backend: :direct }).generate
        err = StringIO.new
        args = %w[certify mini.flexr.rb --artifact direct.rb --native -o direct.json -- -b direct]
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        direct = JSON.parse(File.binread("direct.json"))
        expect(direct).to include("schema" => 3, "certify_arguments" => ["--native"], "generator_arguments" => %w[--backend direct])
        expect(direct.dig("parity", "native", "scanned")).to be_positive
        expect(Flexr::CLI.run(%w[certify --verify direct.json], out: StringIO.new, err: err)).to eq(0), err.string
      end
    end
  end

  it "refuses a lexer that the native adapter always leaves to Ruby" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("states.flexr.rb", <<~RUBY)
          require 'flexr'
          class States < Flexr::Lexer
            rule(/[a-z]+/, emit: :WORD)
            rule(/"/) { push :string }
            state(:string) do
              rule(/[^"]+/, emit: :BODY)
              rule(/"/) { pop }
            end
          end
        RUBY
        Flexr::Generator.new("states.flexr.rb", output: "states.rb").generate
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify states.flexr.rb --artifact states.rb --native], out: StringIO.new, err: err))
          .to eq(1)
        expect(err.string).to include("native verification never called Flexr::Native::Table")
      end
    end
  end
end
