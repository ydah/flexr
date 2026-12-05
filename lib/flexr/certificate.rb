# frozen_string_literal: true

require "digest"
require "json"
require "optparse"
require "pathname"
require_relative "skeleton"
require_relative "skeleton/verification"

module Flexr
  module Certificate
    module_function

    def run(args, out)
      artifact = baseline = output = verify = nil
      OptionParser.new do |parser|
        parser.require_exact = true
        parser.on("--artifact FILE") { |value| artifact = value }
        parser.on("--baseline REF") { |value| baseline = value }
        parser.on("-o FILE", "--output FILE") { |value| output = value }
        parser.on("--verify FILE") { |value| verify = value }
      end.parse!(args)
      if verify
        raise ArgumentError, "--verify takes only a certificate" if args.any? || artifact || baseline || output
        recorded = JSON.parse(File.binread(verify))
        raise CompileError, "unsupported certificate format" unless recorded.is_a?(Hash) && recorded["schema"] == 1
        spec = project_path(recorded.fetch("spec"))
        artifact = project_path(recorded.fetch("artifact"))
        raise CompileError, "specification digest differs" unless spec_digest(spec) == recorded.fetch("spec_digest")
        raise CompileError, "artifact digest differs" unless Digest::SHA256.file(artifact).hexdigest == recorded.fetch("artifact_digest")
        result = build(spec, artifact, recorded.dig("baseline", "commit"))
        raise CompileError, "certificate does not match the current inputs and verification results" unless
          JSON.parse(JSON.generate(result)) == recorded

        out.puts "Certificate verified."
        return 0
      end

      raise ArgumentError, "certify requires a single spec and --artifact FILE" unless args.length == 1 && artifact
      [args.first, artifact].each { |path| ArtifactWriter.ensure_distinct!(path, output) } if output
      body = "#{JSON.pretty_generate(build(args.first, artifact, baseline))}\n"
      output ? ArtifactWriter.write!(output, body) : out.write(body)
      0
    rescue JSON::ParserError, KeyError, TypeError => e
      raise CompileError, "invalid certificate: #{e.message}"
    end

    def project_path(path)
      raise CompileError, "certificate paths must be strings" unless path.is_a?(String)
      relative = Pathname.new(File.realpath(path)).relative_path_from(Pathname.new(File.realpath(".")))
      raise CompileError, "certificate input is outside the current project" if relative.each_filename.first == ".."
      relative.to_s
    end

    def spec_digest(path)
      Digest::SHA256.hexdigest(File.binread(path).gsub(/\r\n?/, "\n"))
    end

    def diff_input(parsed, compiled)
      Source::SemanticDiff::Input.from_source(parsed: parsed, compiled: compiled, backend: parsed.config.fetch(:backend))
    end

    def build(spec, artifact, baseline)
      spec = project_path(spec)
      artifact = project_path(artifact)
      bytes = File.binread(artifact)
      standalone = bytes[/^# standalone: (true|false)$/, 1] == "true"
      options = { standalone: standalone }
      raise CompileError, "artifact does not match a fresh static generation" unless Generator.new(spec, options: options).generate.b == bytes

      parsed = CLI.read_spec(spec)
      compiled = CLI.compile(parsed, retain_firstmatch_order: parsed.config.fetch(:backend) == :firstmatch)
      report = Skeleton.new(compiled, encoding: parsed.config.fetch(:encoding)).report
      parity = Skeleton::Verification.new(spec, class_name: parsed.class_name, options: {}).compare(report.fetch(:cases))
      raise CompileError, "skeleton verification found mismatched token streams" if parity.fetch(:mismatches).any?

      result = {
        schema: 1, spec: spec, artifact: artifact,
        spec_digest: spec_digest(spec),
        artifact_digest: Digest::SHA256.hexdigest(bytes),
        payload_digest: bytes[/^# spec-digest: sha256:([0-9a-f]{64})$/, 1],
        flexr_version: VERSION, unicode_version: Unicode::VERSION,
        capabilities: CLI.lexer_capabilities(parsed, compiled, Options.default).names.to_a,
        coverage: report.fetch(:coverage), parity: parity
      }
      if parsed.respond_to?(:reject_states) && parsed.reject_states&.any?
        result[:unverified_states] = parsed.reject_states.sort.map do |state|
          { state: state, reason: "a rule in this state can call reject!" }
        end
      end
      if baseline
        require_relative "source/semantic_diff"
        require_relative "source/git_revision"
        revision = Source::GitRevision.read(spec, baseline)
        previous = Source::PrismReader.new(revision.source, path: spec).read
        prior = CLI.compile(previous, retain_firstmatch_order: previous.config.fetch(:backend) == :firstmatch)
        states = Source::SemanticDiff.new(diff_input(previous, prior), diff_input(parsed, compiled),
                                          limit: Options.default.max_dfa_states).states
        result[:baseline] = { commit: revision.commit, states: states.map { |state| CLI.diff_state_json(state) } }
      end
      result
    end
  end
end
