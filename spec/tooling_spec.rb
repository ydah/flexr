# frozen_string_literal: true

require "json"
require "open3"
require "tempfile"

require_relative "../benchmark/run"

RSpec.describe "verification tooling" do
  let(:root) { File.expand_path("..", __dir__) }

  def verification_script(body)
    Tempfile.create(["flexr-verification-", ".rb"]) do |file|
      file.binmode
      file.write("require 'rake'\nload 'Rakefile'\n#{body}")
      file.flush
      Open3.capture3(RbConfig.ruby, "-Ilib", file.path, chdir: root)
    end
  end

  it "keeps golden verification independent of the release version" do
    script = <<~RUBY
      ["2.0.0.pre.1", "99.0.0"].each do |version|
        Flexr.send(:remove_const, :VERSION)
        Flexr.const_set(:VERSION, version)
        Rake::Task["golden:verify"].reenable
        Rake::Task["golden:verify"].invoke
      end
    RUBY
    _stdout, stderr, status = verification_script(script)

    expect(status).to be_success, stderr
  end

  it "preserves readable snapshots and saves a comparable actual file on mismatch" do
    script = <<~'RUBY'
      Dir.mktmpdir("flexr-golden-task-") do |directory|
        Dir.chdir(directory) do
          FlexrVerification.send(:remove_const, :ROOT)
          FlexrVerification.const_set(:ROOT, directory)
          FlexrVerification.send(:remove_const, :VERIFICATION_SPECS)
          spec = File.join(directory, "lexer.flexr")
          FlexrVerification.const_set(:VERIFICATION_SPECS, [spec])
          File.binwrite(spec, "%%\na  emit :A\n%%\nclass GoldenTaskFixture < Flexr::Lexer\nend\n")
          Rake::Task["golden:update"].invoke
          expected_path = FlexrVerification.golden_path(spec)
          expected = File.binread(expected_path)
          abort "golden is not readable Ruby" unless expected.include?("def scan_one")
          File.binwrite(expected_path, expected.gsub("\n", "\r\n"))
          Rake::Task["golden:verify"].invoke
          saved = File.binread(expected_path)
          File.binwrite(spec, File.binread(spec).sub("a  emit", "b  emit"))
          Rake::Task["golden:verify"].reenable
          begin
            Rake::Task["golden:verify"].invoke
            abort "changed code was accepted"
          rescue SystemExit => error
            actual = File.join(directory, "tmp/golden", File.basename(expected_path))
            abort "expected snapshot was overwritten" unless File.binread(expected_path) == saved
            abort "actual snapshot was not saved" unless File.file?(actual)
            abort "actual snapshot did not change" if File.binread(actual) == expected
            puts "expected snapshot preserved; actual source saved"
            exit error.status
          end
        end
      end
    RUBY
    stdout, stderr, status = verification_script(script)

    expect(status.exitstatus).to eq(1)
    expect(stdout).to include("expected snapshot preserved; actual source saved")
    expect(stderr).to include("golden mismatch", "git diff --no-index")
  end

  it "keeps golden, acceleration, and dogfood gates independent" do
    script = <<~RUBY
      require "rake"
      load "Rakefile"
      %w[golden:verify accel:equivalence dogfood:verify].each do |name|
        puts "\#{name}:\#{Rake::Task[name].prerequisites.inspect}"
      end
    RUBY
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script, chdir: root)

    expect(status).to be_success, stderr
    expect(stdout).to include("golden:verify:[]", "accel:equivalence:[]", "dogfood:verify:[]")
  end

  it "leaves the compiler tokenizer intact across runtime and generated checks" do
    script = <<~RUBY
      spec = FlexrVerification::TOKENIZER_SPEC
      require "flexr/regexp/tokenizer"
      tokenizer = Flexr::Regexp::SourceLexer
      runtime = FlexrVerification.load_runtime(spec)
      abort "runtime replaced compiler tokenizer" if tokenizer.equal?(runtime) || runtime.__flexr_generated?
      FlexrVerification.send(:remove_const, :VERIFICATION_SPECS)
      FlexrVerification.const_set(:VERIFICATION_SPECS, [spec])
      Rake::Task["dogfood:verify"].invoke
      abort "dogfood replaced the compiler tokenizer" unless Flexr::Regexp::SourceLexer.equal?(tokenizer)
      Rake::Task["accel:equivalence"].invoke
    RUBY
    _stdout, stderr, status = verification_script(script)

    expect(status).to be_success, stderr
  end

  it "verifies runtime and generated lexers without external Ruby parsers" do
    script = <<~RUBY
      require "rake"
      load "Rakefile"
      module Kernel
        alias_method :flexr_original_require, :require

        def require(name)
          raise LoadError, "unexpected parser dependency" if %w[prism parser].include?(name.to_s.split("/").first)

          flexr_original_require(name)
        end
      end
      FlexrVerification::VERIFICATION_SPECS.each do |spec|
        FlexrVerification.load_runtime(spec)
        Flexr::Generator.new(spec).generate
      end
    RUBY
    _stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script, chdir: root)

    expect(status).to be_success, stderr
  end

  it "captures tokens and structured errors independently for mode comparisons" do
    script = <<~RUBY
      require "rake"
      load "Rakefile"
      tokens = Class.new(Flexr::Lexer) { rule(/a/) { emit :A } }
      failure = Class.new(Flexr::Lexer) { rule(/a/) { raise ArgumentError, "action failed" } }

      token_outcome = FlexrVerification.lexer_outcome(tokens, "a")
      error_outcome = FlexrVerification.lexer_outcome(failure, "a")
      abort token_outcome.inspect unless token_outcome == { kind: :tokens, tokens: [[:A, "a"]] }
      abort error_outcome.inspect unless error_outcome.slice(:kind, :class, :message) == {
        kind: :error, class: "ArgumentError", message: "action failed"
      }
    RUBY
    _stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script, chdir: root)

    expect(status).to be_success, stderr
  end

  it "fails benchmark verification when its baseline is missing" do
    missing = File.join(Dir.tmpdir, "flexr-missing-baseline-#{Process.pid}.json")
    _stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "benchmark/run.rb",
                                             "--baseline", missing, "--json", chdir: root)

    expect(status.exitstatus).to eq(2)
    expect(stderr).to include("baseline is missing or invalid")
  end

  it "rejects a baseline for changed input identity" do
    baseline = JSON.parse(File.read(File.join(root, "benchmark/baselines/json.json")))
    baseline["source_sha256"] = "changed"
    Tempfile.create(["flexr-baseline-", ".json"]) do |file|
      file.write(JSON.generate(baseline))
      file.flush
      result = baseline.merge("source_sha256" => "current")
      expect(Flexr::Benchmarking::Baseline.check(file.path, result, threshold: 0.1)).to eq(1)
    end
  end

  it "does not gate regressions on the host-dependent handwritten reference" do
    baseline_path = File.join(root, "benchmark/baselines/json.json")
    baseline = JSON.parse(File.read(baseline_path))
    result = baseline.merge(
      "modes" => baseline.fetch("modes").merge(
        "handwritten" => baseline.fetch("modes").fetch("handwritten").merge("mb_per_s" => 0.001)
      ),
      "relative_to_handwritten" => { "runtime" => 0.18, "generated" => 0.18 }
    )

    expect(Flexr::Benchmarking::Baseline.check(baseline_path, result, threshold: 0.1)).to eq(0)
  end

  it "enforces the measured handwritten performance floor" do
    baseline_path = File.join(root, "benchmark/baselines/json.json")
    baseline = JSON.parse(File.read(baseline_path))
    result = baseline.merge(
      "relative_to_handwritten" => { "runtime" => 0.179, "generated" => 0.18 }
    )

    expect(Flexr::Benchmarking::Baseline.check(baseline_path, result, threshold: 0.1)).to eq(1)
  end

  it "supports a portable baseline gate without the host-dependent absolute floor" do
    baseline_path = File.join(root, "benchmark/baselines/json.json")
    baseline = JSON.parse(File.read(baseline_path))
    result = baseline.merge(
      "relative_to_handwritten" => { "runtime" => 0.17, "generated" => 0.17 }
    )

    expect(Flexr::Benchmarking::Baseline.check(baseline_path, result, threshold: 0.1, floor: 0.0)).to eq(0)
    expect(Flexr::Benchmarking::Baseline.check(baseline_path, result, threshold: 0.1)).to eq(1)
  end
end
