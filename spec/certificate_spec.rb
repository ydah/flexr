# frozen_string_literal: true

require "json"
require "stringio"

RSpec.describe "flexr certify" do
  def with_rubylib(path)
    previous = ENV.fetch("RUBYLIB", nil)
    ENV["RUBYLIB"] = [path, File.expand_path("../lib", __dir__)].join(File::PATH_SEPARATOR)
    yield
  ensure
    ENV["RUBYLIB"] = previous
  end

  it "reproduces a certificate and detects changed evidence, inputs and artifacts" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr", "%%\na  emit :WORD\n%%\nclass Mini < Flexr::Lexer\nend\n")
        Flexr::Generator.new("mini.flexr", output: "mini.rb").generate
        args = %w[certify mini.flexr --artifact mini.rb -o cert.json]
        err = StringIO.new
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        first = File.binread("cert.json")
        report = JSON.parse(first)
        expect(report.fetch("parity")).to include("modes" => %w[runtime generated standalone], "mismatches" => [])
        expect(report).not_to have_key("unverified_states")
        expect(Flexr::CLI.run(args, err: err)).to eq(0)
        expect(File.binread("cert.json")).to eq(first)
        verify = %w[certify --verify cert.json]
        out = StringIO.new
        expect(Flexr::CLI.run(verify, out: out, err: err)).to eq(0)
        expect(out.string).to eq("Certificate verified.\n")
        report["coverage"]["total"] += 1
        File.write("cert.json", JSON.generate(report))
        expect(Flexr::CLI.run(verify, err: err)).to eq(1)
        File.binwrite("cert.json", first)
        File.write("mini.flexr", "\n", mode: "a")
        expect(Flexr::CLI.run(verify, err: (err = StringIO.new))).to eq(1)
        expect(err.string).to include("specification digest differs")
        File.write("mini.flexr", File.read("mini.flexr").delete_suffix("\n"))
        File.write("mini.rb", "# tampered\n", mode: "a")
        expect(Flexr::CLI.run(verify, err: (err = StringIO.new))).to eq(1)
        expect(err.string).to include("artifact digest differs")
        expect(Flexr::CLI.run(args, err: err)).to eq(1)
        expect(File.binread("cert.json")).to eq(first)
      end
    end
  end

  it "explains arguments that it cannot certify" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr", "%%\na  emit :WORD\n%%\nclass Mini < Flexr::Lexer\nend\n")
        Flexr::Generator.new("mini.flexr", output: "mini.rb").generate
        {
          %w[mini.flexr] => "certify requires a single spec and --artifact FILE",
          %w[--artifact mini.rb] => "certify requires a single spec and --artifact FILE",
          %w[mini.flexr --artifact mini.rb -- other.flexr] => "unexpected generator argument: other.flexr",
          %w[mini.flexr --artifact mini.rb -- --profile corpus/*.txt] => 'profile pattern matched no regular files: "corpus/*.txt"',
          %w[--verify cert.json -o other.json] => "--verify takes only a certificate"
        }.each do |arguments, message|
          err = StringIO.new
          expect(Flexr::CLI.run(["certify", *arguments], out: StringIO.new, err: err)).to eq(2), message
          expect(err.string).to include(message)
        end
      end
    end
  end

  it "records empty argument and input lists for a default certificate" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr", "%%\na  emit :WORD\n%%\nclass Mini < Flexr::Lexer\nend\n")
        Flexr::Generator.new("mini.flexr", output: "mini.rb", options: { standalone: true }).generate
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify mini.flexr --artifact mini.rb -o cert.json --], err: err)).to eq(0), err.string
        report = JSON.parse(File.binread("cert.json"))
        expect(report).to include("schema" => 3, "certify_arguments" => [], "generator_arguments" => [], "generator_inputs" => [])
        expect(Flexr::CLI.run(%w[certify --verify cert.json], out: StringIO.new, err: err)).to eq(0), err.string
      end
    end
  end

  it "reads the standalone setting and digest from the generated metadata" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        source = <<~RUBY
          %%
          "a"  emit :A
          %%
          # standalone: false
          # spec-digest: sha256:#{'0' * 64}
          class Mini < Flexr::Lexer
          end
          __END__

          # standalone: false
          # spec-digest: sha256:#{'f' * 64}
        RUBY
        source << ("\n" * 1024)
        File.binwrite("mini.flexr", source.gsub("\n", "\r\n"))
        generated = Flexr::Generator.new("mini.flexr", output: "mini.rb", options: { standalone: true }).generate
        digest = generated[/^# spec-digest: sha256:([0-9a-f]{64})\n# artifact-schema: /, 1]
        expect(digest).not_to be_nil
        args = %w[certify mini.flexr --artifact mini.rb -o cert.json]
        err = StringIO.new
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        expect(JSON.parse(File.read("cert.json")).fetch("payload_digest")).to eq(digest)
      end
    end
  end

  it "asks users to regenerate certificates from earlier schemas" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "old.json")
      [1, 2].each do |schema|
        File.write(path, JSON.generate(schema: schema))
        err = StringIO.new
        expect(Flexr::CLI.run(["certify", "--verify", path], err: err)).to eq(1)
        expect(err.string).to include("unsupported certificate format", "flexr certify")
      end
    end
  end

  it "records profile corpus files and replays the profiled artifact" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr", "%%\n[a-z]+  emit :WORD\n[ ]+  emit(nil, text)\n%%\nclass Mini < Flexr::Lexer\nend\n")
        FileUtils.mkdir_p("corpus")
        File.write("corpus/a.txt", Array.new(8) { "a" * 2000 }.join(" "))
        File.write("corpus/b.txt", Array.new(8) { "b" * 1000 }.join(" "))
        Flexr::Generator.new("mini.flexr", output: "mini.rb", options: { profile: ["corpus/*.txt"], table_format: :packed }).generate
        expect(File.binread("mini.rb")).to include('# profile-strategies: {"loops":{},"whole_tokens":{"initial":[97,98]}}')
        err = StringIO.new
        args = ["certify", "mini.flexr", "--artifact", "mini.rb", "-o", "cert.json",
                "--", "--table-format", "packed", "--profile", "corpus/*.txt"]
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        first = File.binread("cert.json")
        report = JSON.parse(first)
        expect(report).to include(
          "schema" => 3, "certify_arguments" => [],
          "generator_arguments" => %w[--table-format packed --profile corpus/a.txt --profile corpus/b.txt]
        )
        expect(report.fetch("generator_inputs")).to eq(%w[corpus/a.txt corpus/b.txt].map do |path|
          { "path" => path, "sha256" => Digest::SHA256.file(path).hexdigest }
        end)
        expect(report.fetch("parity")).to include("modes" => %w[runtime generated standalone], "mismatches" => [])
        verify = %w[certify --verify cert.json]
        expect(Flexr::CLI.run(verify, out: StringIO.new, err: err)).to eq(0), err.string

        File.write("corpus/c.txt", "c" * 4000)
        expect(Flexr::CLI.run(verify, out: StringIO.new, err: err)).to eq(0), err.string
        expect(Flexr::CLI.run(args, err: err)).to eq(1)
        expect(File.binread("cert.json")).to eq(first)

        err = StringIO.new
        File.write("corpus/b.txt", "b", mode: "a")
        expect(Flexr::CLI.run(verify, err: err)).to eq(1)
        expect(err.string).to include("generator input digest differs: corpus/b.txt")
        File.delete("corpus/b.txt")
        expect(Flexr::CLI.run(verify, err: err)).to eq(1)
        expect(err.string).to include("generator input is missing: corpus/b.txt")

        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify mini.flexr --artifact mini.rb -o corpus/a.txt -- --profile corpus/a.txt],
                              err: err)).to eq(2)
        expect(err.string).to include("refusing to overwrite input file: corpus/a.txt")
        expect(File.binread("corpus/a.txt")).to start_with("a" * 2000)
      end
    end
  end

  it "replays profile and grammar paths whose names begin with a dash" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr", "%%\n[a-z]+  emit :WORD\n%%\nclass Mini < Flexr::Lexer\nend\n")
        File.write("-corpus.txt", "abc")
        File.write("-parser.y", "%token WORD\n%%\nprogram: WORD ;\n")
        require "flexr/grammar/lrama"
        allow(Flexr::Grammar::Lrama).to receive(:read).with("./-parser.y").and_return([%i[WORD]])
        options = { profile: ["./-corpus.txt"], lrama_grammar: "./-parser.y" }
        Flexr::Generator.new("mini.flexr", output: "mini.rb", options: options).generate

        err = StringIO.new
        args = %w[certify mini.flexr --artifact mini.rb -o cert.json -- --profile ./-corpus.txt --lrama-grammar ./-parser.y]
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        report = JSON.parse(File.binread("cert.json"))
        expect(report.fetch("generator_arguments")).to eq(%w[--lrama-grammar ./-parser.y --profile ./-corpus.txt])
        expect(Flexr::CLI.run(%w[certify --verify cert.json], out: StringIO.new, err: err)).to eq(0), err.string
      end
    end
  end

  it "rejects forged generator settings before regenerating" do
    Dir.mktmpdir do |root|
      File.write(File.join(root, "outside.y"), "%%\n")
      dir = File.join(root, "project")
      Dir.mkdir(dir)
      Dir.chdir(dir) do
        File.write("mini.flexr", "%%\na  emit :WORD\n%%\nclass Mini < Flexr::Lexer\nend\n")
        Flexr::Generator.new("mini.flexr", output: "mini.rb", options: { backend: :direct }).generate
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify mini.flexr --artifact mini.rb -o cert.json], err: err)).to eq(1)
        expect(err.string).to include("artifact does not match a fresh static generation")
        args = %w[certify mini.flexr --artifact mini.rb -o cert.json -- -b direct]
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        report = JSON.parse(File.binread("cert.json"))
        expect(report).to include("generator_arguments" => %w[--backend direct], "generator_inputs" => [])

        File.write("local.y", "%%\n")
        forged = {
          ["--eval"] => "remove --eval",
          ["--backend", "direct", "--warn-as-error"] => "certify cannot reproduce --warn-as-error",
          ["--backend", "direct", "-o", "mini.rb"] => "remove -o after --",
          ["--backend", "direct", "--lrama-grammar", "../outside.y"] => "certificate input is outside the current project",
          ["--backend", "direct", "--lrama-grammar", "absent.y"] => "certificate input is missing: absent.y",
          ["--backend", "direct", "--check-only"] => "unknown option: --check-only",
          ["-b", "direct"] => "generator arguments are not in canonical form"
        }
        forged.each do |arguments, message|
          File.write("forged.json", JSON.generate(report.merge("generator_arguments" => arguments)))
          err = StringIO.new
          expect(Flexr::CLI.run(%w[certify --verify forged.json], err: err)).not_to eq(0)
          expect(err.string).to include(message)
        end
        { "generator_arguments" => [1], "generator_inputs" => ["local.y"] }.each do |name, value|
          File.write("forged.json", JSON.generate(report.merge(name => value)))
          err = StringIO.new
          expect(Flexr::CLI.run(%w[certify --verify forged.json], err: err)).to eq(1)
          expect(err.string).to include(name.tr("_", " "), "must be")
        end
        File.write("forged.json", JSON.generate(report.merge("generator_arguments" => [])))
        expect(Flexr::CLI.run(%w[certify --verify forged.json], err: err)).to eq(1)
        File.write("forged.json", JSON.generate(report.merge("generator_inputs" => [{ "path" => "local.y", "sha256" => "0" * 64 }])))
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify --verify forged.json], err: err)).to eq(1)
        expect(err.string).to include("generator input digest differs: local.y")
        inputs = [{ "path" => "local.y", "sha256" => Digest::SHA256.file("local.y").hexdigest }]
        File.write("forged.json", JSON.generate(report.merge("generator_inputs" => inputs)))
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify --verify forged.json], err: err)).to eq(1)
        expect(err.string).to include("certificate does not match the current inputs")
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify --verify cert.json -- --backend table], err: err)).to eq(2)
        expect(err.string).to include("--verify takes only a certificate")
      end
    end
  end

  it "refuses native certification without a native scan and accepts only the recorded selector" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr", "%%\n[a-z]+  emit :WORD\n[ ]+  emit(nil, text)\n%%\nclass Mini < Flexr::Lexer\nend\n")
        Flexr::Generator.new("mini.flexr", output: "mini.rb").generate
        FileUtils.mkdir_p(%w[missing/flexr inert/flexr])
        File.write("missing/flexr/native.rb", "require 'flexr'\nrequire 'flexr_native_ext_absent'\n")
        File.write("inert/flexr/native.rb", "require 'flexr'\nmodule Flexr\n  module Native\n    class Table; end\n  end\nend\n")
        missing = File.expand_path("missing")
        inert = File.expand_path("inert")
        args = %w[certify mini.flexr --artifact mini.rb --native -o cert.json]
        {
          missing => "flexr-native is not available: cannot load such file -- flexr_native_ext_absent",
          inert => "native verification never called Flexr::Native::Table"
        }.each do |library, message|
          err = StringIO.new
          expect(with_rubylib(library) { Flexr::CLI.run(args, err: err) }).to eq(1)
          expect(err.string).to include(message)
        end
        expect(File).not_to exist("cert.json")

        err = StringIO.new
        expect(with_rubylib(inert) { Flexr::CLI.run(%w[certify mini.flexr --artifact mini.rb -o cert.json], err: err) })
          .to eq(0), err.string
        report = JSON.parse(File.binread("cert.json"))
        expect(report).to include("certify_arguments" => [])
        expect(report.fetch("parity").fetch("modes")).to eq(%w[runtime generated standalone])

        forged = {
          ["-r", "evil"] => "unsupported certify argument: -r",
          ["--native", "--native"] => "certify arguments are not in canonical form",
          "--native" => "certify arguments must be strings",
          ["--native"] => "native verification never called Flexr::Native::Table"
        }
        forged.each do |arguments, message|
          File.write("forged.json", JSON.generate(report.merge("certify_arguments" => arguments)))
          err = StringIO.new
          expect(with_rubylib(inert) { Flexr::CLI.run(%w[certify --verify forged.json], err: err) }).not_to eq(0)
          expect(err.string).to include(message)
        end
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify --verify cert.json --native], err: err)).to eq(2)
        expect(err.string).to include("--verify takes only a certificate")

        File.write("loads_native.flexr", File.read("mini.flexr").sub("class Mini", "require 'flexr/native'\nclass Mini"))
        Flexr::Generator.new("loads_native.flexr", output: "loads_native.rb").generate
        err = StringIO.new
        args = %w[certify loads_native.flexr --artifact loads_native.rb]
        expect(with_rubylib(inert) { Flexr::CLI.run(args, out: StringIO.new, err: err) }).to eq(0), err.string

        Flexr::Generator.new("mini.flexr", output: "standalone.rb", options: { standalone: true }).generate
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify mini.flexr --artifact standalone.rb --native], err: err)).to eq(2)
        expect(err.string).to include("certify --native requires an artifact that loads the flexr gem")
      end
    end
  end

  it "compares parser-state masks with runtime expect filtering" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("mini.flexr", <<~RUBY)
          %%
          [a-z]+  emit :WORD
          [0-9]+  emit :NUM
          [a-z0-9]+  emit :NAME
          [ ]+  emit(nil, text)
          %%
          class Mini < Flexr::Lexer
          end
        RUBY
        File.write("parser.y", "%%\nprogram: WORD | NUM ;\n")
        require "flexr/grammar/lrama"
        allow(Flexr::Grammar::Lrama).to receive(:read).with("parser.y").and_return([%i[WORD], %i[NUM NAME], %i[WORD], %i[NAME NUM]])
        Flexr::Generator.new("mini.flexr", output: "mini.rb", options: { lrama_grammar: "parser.y" }).generate
        err = StringIO.new
        args = %w[certify mini.flexr --artifact mini.rb -o cert.json -- --lrama-grammar ./parser.y]
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        report = JSON.parse(File.binread("cert.json"))
        expect(report.fetch("generator_arguments")).to eq(%w[--lrama-grammar parser.y])
        expect(report.fetch("capabilities")).to include("parser_contexts")
        parity = report.fetch("parity")
        expect(parity).to include("parser_states" => [0, 1], "mismatches" => [])
        cases = Flexr::Skeleton.new(Flexr::CLI.compile(Flexr::CLI.read_spec("mini.flexr")), encoding: Encoding::UTF_8).report
        expect(parity.fetch("compared")).to eq(cases.fetch(:cases).length * 2)
        expect(Flexr::CLI.run(%w[certify --verify cert.json], out: StringIO.new, err: err)).to eq(0), err.string

        parsed = Flexr::CLI.read_spec("mini.flexr")
        cases = [{ state: :initial, input: "ab 12" }]
        verification = Flexr::Skeleton::Verification.new("mini.flexr", class_name: parsed.class_name,
                                                         options: { lrama_grammar: "parser.y" })
        result = verification.compare(cases, contexts: [{ parser_state: 0, expect: %i[NUM] }])
        expect(result.fetch(:mismatches).length).to eq(1)

        File.write("parser.y", "%%\nprogram: WORD ;\n")
        err = StringIO.new
        expect(Flexr::CLI.run(%w[certify --verify cert.json], err: err)).to eq(1)
        expect(err.string).to include("generator input digest differs: parser.y")
      end
    end
  end

  it "pins a baseline to its commit and reproduces its witness after HEAD moves" do
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        source = "%%\na  emit :WORD\n%%\nclass Mini < Flexr::Lexer\nend\n"
        File.write("mini.flexr", source)
        git = ["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
        expect(system(*git, "init", "-q")).to be(true)
        expect(system(*git, "add", "mini.flexr")).to be(true)
        expect(system(*git, "commit", "-qm", "old lexer")).to be(true)
        File.write("mini.flexr", source.sub(":WORD", ":LETTER"))
        Flexr::Generator.new("mini.flexr", output: "mini.rb").generate
        err = StringIO.new
        args = %w[certify mini.flexr --artifact mini.rb --baseline HEAD -o cert.json]
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        baseline = JSON.parse(File.binread("cert.json")).fetch("baseline")
        expect(baseline.fetch("commit")).to eq(IO.popen([*git, "rev-parse", "HEAD"], &:read).chomp)
        expect(baseline.fetch("states")).to include(hash_including("state" => "initial", "input" => "a"))
        expect(system(*git, "commit", "-qam", "changed lexer")).to be(true)
        expect(Flexr::CLI.run(%w[certify --verify cert.json], out: StringIO.new, err: err)).to eq(0), err.string

        File.write("mini.flexr", source.sub("a  emit :WORD", "a  emit :WORD\nab  emit :PAIR").sub("%%", "%backend firstmatch\n%%"))
        expect(system(*git, "commit", "-qam", "firstmatch lexer")).to be(true)
        File.write("mini.flexr", File.read("mini.flexr").sub(/(a .*\n)(ab .*\n)/, '\2\1'))
        Flexr::Generator.new("mini.flexr", output: "mini.rb").generate
        expect(Flexr::CLI.run(args, err: err)).to eq(0), err.string
        expect(JSON.parse(File.binread("cert.json")).dig("baseline", "states"))
          .to include(hash_including("state" => "initial", "input" => "ab"))
      end
    end
  end
end
