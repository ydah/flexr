# frozen_string_literal: true

require "json"
require "stringio"

RSpec.describe "flexr skeleton" do
  def run_skeleton(source, *flags, directory: nil)
    return Dir.mktmpdir("flexr-skeleton-") { |dir| run_skeleton(source, *flags, directory: dir) } unless directory

    path = File.join(directory, "lexer.flexr")
    File.binwrite(path, source)
    stdout = StringIO.new
    stderr = StringIO.new
    status = Flexr::CLI.run(["skeleton", path, *flags], out: stdout, err: stderr)
    [status, stdout.string, stderr.string]
  end

  it "reports shortest reaching inputs for each state and observes end anchors" do
    source = <<~RUBY
      %x quoted
      %%
      ab|c  emit :INITIAL
      <quoted>^q$  emit :ANCHORED
      <quoted>"qw"  emit :LONG
      %%
      class SkeletonLexer < Flexr::Lexer
      end
    RUBY

    status, stdout, stderr = run_skeleton(source, "--format", "json")
    expect(status).to eq(0), stderr
    report = JSON.parse(stdout)
    expect(report.fetch("coverage")).to include("covered" => 5, "total" => 5, "uncovered" => [])
    grouped = report.fetch("cases").group_by { |item| item.fetch("state") }
    expect(grouped.fetch("initial").map { |item| item.fetch("input") }).to eq(["", "a", "c", "ab"])
    quoted = grouped.fetch("quoted").to_h { |item| [item.fetch("input"), item] }
    expect(quoted.keys).to eq(["", "q", "qw"])
    expect(quoted.fetch("q").fetch("rule_bodies")).to eq([{ "rule" => 1, "bytes" => 1 }])
    expect(quoted.fetch("qw").fetch("rule_bodies")).to eq([{ "rule" => 2, "bytes" => 2 }])
    covered = report.fetch("cases").flat_map do |item|
      item.fetch("transitions").map { |edge| [item.fetch("state"), edge] }
    end.uniq
    expect(covered.size).to eq(report.dig("coverage", "covered"))
    expect(report).not_to have_key("verification")
    expect(run_skeleton(source, "--format", "json")[1]).to eq(stdout)

    status, verified, stderr = run_skeleton(source, "--verify", "--format", "json", "--backend", "direct")
    expect(status).to eq(0), stderr
    expect(JSON.parse(verified).fetch("verification")).to include("matched" => 7, "compared" => 7)
  end

  it "verifies a rule file with a require relative to the specification" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.l")
      File.write(File.join(directory, "tokens.rb"), "WORD = :WORD")
      File.write(path, <<~RULES)
        %%
        [a-z]+  emit WORD
        %%
        require_relative "tokens"
        class SkeletonLexer < Flexr::Lexer
        end
      RULES

      output = StringIO.new
      errors = StringIO.new
      status = Flexr::CLI.run(["skeleton", path, "--verify", "--format", "json"], out: output, err: errors)
      expect(status).to eq(0), errors.string
      expect(JSON.parse(output.string).fetch("verification"))
        .to include("modes" => %w[runtime generated standalone], "mismatches" => [])
    end
  end

  it "completes UTF-8 witnesses and reports edges with no valid input" do
    source = <<~'RUBY'
      %%
      é  emit :LETTER
      \xFF  emit :BYTE
      %%
      class SkeletonLexer < Flexr::Lexer
      end
    RUBY

    status, stdout, stderr = run_skeleton(source, "--format", "json")
    expect(status).to eq(0), stderr
    report = JSON.parse(stdout)
    expect(report.fetch("cases").map { |item| item.fetch("input") }).to eq(["", "é"])
    coverage = report.fetch("coverage")
    expect(coverage).to include("covered" => 2, "total" => 3)
    expect(coverage.fetch("uncovered")).to match([a_hash_including("state" => "initial", "reason" => "no_valid_input")])
    expect(report.fetch("cases").last.fetch("transitions").length).to eq(2)
  end

  it "covers the first and last character of each UTF-8 length and lead byte" do
    bounds = [0x7f, 0x80, 0x7ff, 0x800, 0xfff, 0x1000, 0xcfff, 0xd000, 0xd7ff, 0xe000, 0xffff, 0x10000, 0x3ffff, 0x40000, 0xfffff, 0x100000, 0x10ffff]
    characters = bounds.map { |codepoint| [codepoint].pack("U") }
    rules = bounds.each_with_index.map { |codepoint, index| "\\u{#{codepoint.to_s(16)}}  emit :T#{index}" }
    inputs = lambda do |lines|
      source = ["%%", *lines, "%%", "class SkeletonLexer < Flexr::Lexer", "end", ""].join("\n")
      status, stdout, stderr = run_skeleton(source, "--format", "json")
      expect(status).to eq(0), stderr
      JSON.parse(stdout).fetch("cases").map { |item| item.fetch("input") }
    end

    expect(inputs.call(rules)).to match_array(["", *characters])
    illegal = ['\xE0\x9F\x80', '\xED\xA0\x80', '\xF0\x8F\x80\x80', '\xF4\x90\x80\x80']
    expect(inputs.call(["#{illegal.join('|')}  emit :BYTES"]).flat_map(&:chars)).to all(be_valid_encoding)
  end

  it "does not count illegal UTF-8 continuations as covered transitions" do
    source = <<~'RUBY'
      %%
      \xE0\x9F\x80|\xE0\xA0\x80  emit :THREE_BYTES
      %%
      class SkeletonLexer < Flexr::Lexer
      end
    RUBY

    status, stdout, stderr = run_skeleton(source, "--format", "json")
    expect(status).to eq(0), stderr
    report = JSON.parse(stdout)
    expect(report.fetch("cases").map { |item| item.fetch("input").bytes }).to eq([[], [0xe0, 0xa0, 0x80]])
    coverage = report.fetch("coverage")
    expect(coverage).to include("covered" => 3, "total" => 4)
    expect(coverage.fetch("uncovered")).to match([a_hash_including("reason" => "no_valid_input")])
  end

  it "keeps static generation free of spec execution and verifies all three modes explicitly" do
    Dir.mktmpdir("flexr-skeleton-") do |directory|
      marker = File.join(directory, "executed")
      File.binwrite(File.join(directory, "helper.rb"), 'VERIFIED_VALUE = :FROM_HELPER')
      source = <<~RUBY
        %%
        "ab"  File.binwrite(#{marker.inspect}, __FILE__); puts "action output"; emit(VERIFIED_VALUE, text)
        %%
        require_relative "helper"
        class SkeletonLexer < Flexr::Lexer
        end
      RUBY

      status, stdout, stderr = run_skeleton(source, directory: directory)
      expect(status).to eq(0), stderr
      expect(stdout).to include("DFA transitions", '"ab"')
      expect(File).not_to exist(marker)
      status, stdout, stderr = run_skeleton(source, "--format", "json", "--verify", directory: directory)
      expect(status).to eq(0), stderr
      verification = JSON.parse(stdout).fetch("verification")
      expect(verification).to include(
        "modes" => %w[runtime generated standalone], "compared" => 3, "matched" => 3, "mismatches" => []
      )
      expect(File.binread(marker)).to eq(File.join(directory, "lexer.flexr"))
    end
  end

  it "encodes binary input and returns a failed status when execution modes differ" do
    source = <<~'RUBY'
      %encoding BINARY
      %%
      \xFF  emit :BYTE, self.class.__flexr_generated? ? 2 : 1
      %%
      class SkeletonLexer < Flexr::Lexer
      end
    RUBY

    status, stdout, stderr = run_skeleton(source, "--verify", "--format", "json")
    expect(status).to eq(1), stderr
    report = JSON.parse(stdout)
    expect(report.fetch("cases").last.fetch("input")).to eq({ "bytes" => [255] })
    expect(report.fetch("coverage")).to include("covered" => 1, "total" => 1)
    verification = report.fetch("verification")
    expect(verification).to include("matched" => 1, "compared" => 2)
    expect(verification.fetch("mismatches")).to match([
      a_hash_including("input" => { "bytes" => [255] }, "outcomes" => a_hash_including("runtime", "generated", "standalone"))
    ])
  end

  it "rejects the eval option without running the spec" do
    status, _stdout, stderr = run_skeleton('raise "executed"', "--eval")
    expect(status).to eq(2)
    expect(stderr).to include("skeleton requires static")
  end
end
