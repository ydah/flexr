# frozen_string_literal: true

require "json"
require "stringio"

RSpec.describe "flexr certify" do
  it "reproduces a certificate and detects changed evidence, inputs and artifacts" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr.rb", "require 'flexr'\nclass Mini < Flexr::Lexer\n  rule('a', emit: :WORD)\nend\n")
        Flexr::Generator.new("mini.flexr.rb", output: "mini.rb").generate
        args = %w[certify mini.flexr.rb --artifact mini.rb -o cert.json]
        err = StringIO.new
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        first = File.binread("cert.json")
        report = JSON.parse(first)
        expect(report.fetch("parity")).to include("modes" => %w[runtime generated standalone], "mismatches" => [])
        expect(report).not_to have_key("unverified_states")
        expect(Flexr::CLI.run(args, err: err)).to eq(0)
        expect(File.binread("cert.json")).to eq(first)
        verify = %w[certify --verify cert.json]
        expect(Flexr::CLI.run(verify, out: StringIO.new, err: err)).to eq(0)
        report["coverage"]["total"] += 1
        File.write("cert.json", JSON.generate(report))
        expect(Flexr::CLI.run(verify, err: err)).to eq(1)
        File.binwrite("cert.json", first)
        File.write("mini.rb", "# tampered\n", mode: "a")
        expect(Flexr::CLI.run(verify, err: err)).to eq(1)
        expect(Flexr::CLI.run(args, err: err)).to eq(1)
        expect(File.binread("cert.json")).to eq(first)
      end
    end
  end

  it "pins a baseline to its commit and reproduces its witness after HEAD moves" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        source = "require 'flexr'\nclass Mini < Flexr::Lexer\n  rule('a', emit: :WORD)\nend\n"
        File.write("mini.flexr.rb", source)
        git = ["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
        expect(system(*git, "init", "-q")).to be(true)
        expect(system(*git, "add", "mini.flexr.rb")).to be(true)
        expect(system(*git, "commit", "-qm", "old lexer")).to be(true)
        File.write("mini.flexr.rb", source.sub(":WORD", ":LETTER"))
        Flexr::Generator.new("mini.flexr.rb", output: "mini.rb").generate
        err = StringIO.new
        args = %w[certify mini.flexr.rb --artifact mini.rb --baseline HEAD -o cert.json]
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        baseline = JSON.parse(File.binread("cert.json")).fetch("baseline")
        expect(baseline.fetch("commit")).to eq(IO.popen([*git, "rev-parse", "HEAD"], &:read).chomp)
        expect(baseline.fetch("states")).to include(hash_including("state" => "initial", "input" => "a"))
        expect(system(*git, "commit", "-qam", "changed lexer")).to be(true)
        expect(Flexr::CLI.run(%w[certify --verify cert.json], out: StringIO.new, err: err)).to eq(0), err.string
      end
    end
  end
end
