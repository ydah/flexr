# frozen_string_literal: true

require "digest"
require "json"
require "optparse"
require "pathname"
require_relative "skeleton"
require_relative "skeleton/verification"

module Flexr
  module Certificate
    SCHEMA_VERSION = 3

    # Generator settings that certify can reproduce, in canonical argument order.
    SETTINGS = %i[
      backend token_kind accel table_compression table_format max_dfa_states warn_level standalone target_ruby target
      lrama_grammar racc_grammar profile
    ].freeze
    GRAMMARS = { lrama_grammar: :Lrama, racc_grammar: :Racc }.freeze
    GLOB_CHARACTERS = /[*?\[\]{}\\]/
    # Certify selectors that add verification modes, in canonical order.
    # Each one maps to fixed code; a certificate cannot name a library.
    SELECTORS = %w[--native].freeze

    module_function

    def run(args, out)
      separator = args.index("--")
      generation = args.slice!(separator..).drop(1) if separator
      artifact = baseline = output = verify = nil
      selectors = []
      OptionParser.new do |parser|
        parser.require_exact = true
        parser.on("--artifact FILE") { |value| artifact = value }
        parser.on("--baseline REF") { |value| baseline = value }
        parser.on("--native") { selectors |= ["--native"] }
        parser.on("-o FILE", "--output FILE") { |value| output = value }
        parser.on("--verify FILE") { |value| verify = value }
      end.parse!(args)
      if verify
        raise ArgumentError, "--verify takes only a certificate" if
          args.any? || artifact || baseline || output || generation || selectors.any?
        recorded = JSON.parse(File.binread(verify))
        raise CompileError, "unsupported certificate format; regenerate with flexr certify SPEC --artifact FILE" unless
          recorded.is_a?(Hash) && SCHEMA_VERSION.eql?(recorded["schema"])
        selectors = recorded.fetch("certify_arguments")
        verify_selectors!(selectors)
        spec = project_path(recorded.fetch("spec"))
        artifact = project_path(recorded.fetch("artifact"))
        raise CompileError, "specification digest differs" unless spec_digest(spec) == recorded.fetch("spec_digest")
        raise CompileError, "artifact digest differs" unless Digest::SHA256.file(artifact).hexdigest == recorded.fetch("artifact_digest")
        arguments = recorded.fetch("generator_arguments")
        raise CompileError, "generator arguments must be strings" unless arguments.is_a?(Array) && arguments.all?(String)
        verify_inputs!(recorded.fetch("generator_inputs"))
        raise CompileError, "generator arguments are not in canonical form" unless canonical_arguments(arguments) == arguments
        result = build(spec, artifact, recorded.dig("baseline", "commit"), arguments, selectors)
        raise CompileError, "certificate does not match the current inputs and verification results" unless
          JSON.parse(JSON.generate(result)) == recorded

        out.puts "Certificate verified."
        return 0
      end

      raise ArgumentError, "certify requires a single spec and --artifact FILE" unless args.length == 1 && artifact
      arguments = canonical_arguments(generation || [])
      if output
        inputs = input_paths(generator_options(arguments))
        [args.first, artifact, *inputs].each { |path| ArtifactWriter.ensure_distinct!(path, output) }
      end
      body = "#{JSON.pretty_generate(build(args.first, artifact, baseline, arguments, selectors))}\n"
      output ? ArtifactWriter.write!(output, body) : out.write(body)
      0
    rescue JSON::ParserError, KeyError, TypeError => e
      raise CompileError, "invalid certificate: #{e.message}"
    end

    def project_path(path)
      raise CompileError, "certificate paths must be strings" unless path.is_a?(String)
      raise CompileError, "certificate input is missing: #{path}" unless File.exist?(path)

      relative = Pathname.new(File.realpath(path)).relative_path_from(Pathname.new(File.realpath(".")))
      raise CompileError, "certificate input is outside the current project" if relative.each_filename.first == ".."
      relative.to_s
    end

    def spec_digest(path)
      Digest::SHA256.hexdigest(File.binread(path).gsub(/\r\n?/, "\n"))
    end

    def diff_input(parsed, compiled, backend)
      Source::SemanticDiff::Input.from_source(parsed: parsed, compiled: compiled, backend: backend)
    end

    # Parses arguments with the generate command's parser and accepts only
    # settings that change the artifact. Nothing here loads or runs Ruby.
    def generator_options(arguments)
      options, output, rule_number, _, positionals, = CLI.parse(arguments.dup, :generate)
      raise ArgumentError, "certify reads the artifact from --artifact; remove -o after --" if output
      raise ArgumentError, "unexpected generator argument: #{positionals.first}" if positionals.any?
      raise ArgumentError, "certify cannot reproduce --rule" if rule_number

      defaults = Options.default
      changed = options.members.select { |name| name != :overrides && !options.overrides.key?(name) && options[name] != defaults[name] }
      unsupported = changed + (options.overrides.keys - SETTINGS)
      raise ArgumentError, "certify cannot reproduce #{flag(unsupported.first)}" if unsupported.any?

      options
    end

    # Rewrites accepted settings in a fixed order with project-relative paths.
    # Profile globs become one literal --profile argument per corpus file.
    def canonical_arguments(arguments)
      overrides = generator_options(arguments).overrides
      SETTINGS.flat_map do |name|
        next [] unless overrides.key?(name)

        value = overrides.fetch(name)
        case name
        when :standalone then ["--standalone"]
        when :profile then profile_paths(value).flat_map { |path| ["--profile", path] }
        when *GRAMMARS.keys then [flag(name), generator_argument_path(value)]
        else [flag(name), value.to_s]
        end
      end
    end

    def flag(name)
      { eval_mode: "--eval", warn_level: "--warn" }.fetch(name) { "--#{name.to_s.tr('_', '-')}" }
    end

    def generator_argument_path(value)
      path = project_path(value)
      path.start_with?("-") ? "./#{path}" : path
    end

    def profile_paths(patterns)
      paths = patterns.flat_map do |pattern|
        paths = Dir.glob(pattern).select { |path| File.file?(path) }
        raise ArgumentError, "profile pattern matched no regular files: #{pattern.inspect}" if paths.empty?

        paths.map { |path| generator_argument_path(path) }
      end
      paths.uniq.sort.each do |path|
        raise ArgumentError, "certify cannot record a profile path with glob characters: #{path}" if GLOB_CHARACTERS.match?(path)
      end
    end

    def input_paths(options)
      overrides = options.overrides
      (overrides.values_at(*GRAMMARS.keys).compact + Array(overrides[:profile])).uniq
    end

    def verify_selectors!(selectors)
      raise CompileError, "certify arguments must be strings" unless selectors.is_a?(Array) && selectors.all?(String)

      unsupported = selectors - SELECTORS
      raise CompileError, "unsupported certify argument: #{unsupported.first}" if unsupported.any?
      raise CompileError, "certify arguments are not in canonical form" unless
        SELECTORS & selectors == selectors
    end

    def verify_inputs!(inputs)
      raise CompileError, "generator inputs must be a list of objects" unless inputs.is_a?(Array) && inputs.all?(Hash)

      inputs.each do |input|
        path = input.fetch("path")
        raise CompileError, "generator input is missing: #{path}" unless path.is_a?(String) && File.file?(path)
        raise CompileError, "generator input digest differs: #{path}" unless
          Digest::SHA256.file(project_path(path)).hexdigest == input.fetch("sha256")
      end
    end

    # One run per distinct terminal set, keyed by its first parser state.
    def parser_contexts(options)
      name, path = options.overrides.slice(*GRAMMARS.keys).first
      return unless path

      require_relative "grammar/#{name.to_s.delete_suffix('_grammar')}"
      rows = Grammar.const_get(GRAMMARS.fetch(name)).read(path)
      rows.each_with_index.uniq { |terminals, _| terminals.uniq.sort }.map do |terminals, state|
        { parser_state: state, expect: terminals.uniq.sort }
      end
    end

    def artifact_metadata(bytes, target)
      return bytes[%r{\A(?://[^\n]*\n)+}].to_s if target == "js"

      if bytes.include?("\n__END__")
        require "prism"
        data = Prism.parse(bytes).data_loc
        bytes = bytes.byteslice(0, data.start_offset) if data
      end
      bytes.rpartition("\n\n").last
    end

    def build(spec, artifact, baseline, arguments = [], selectors = [])
      options = generator_options(arguments)
      settings = options.overrides
      native = selectors.include?("--native")
      spec = project_path(spec)
      artifact = project_path(artifact)
      bytes = File.binread(artifact)
      metadata = artifact_metadata(bytes, settings[:target])
      standalone = metadata.include?("\n# standalone: true\n")
      generation = standalone ? { standalone: true }.merge(settings) : settings
      # A standalone artifact carries its own runtime, which flexr-native does not extend.
      raise ArgumentError, "certify --native requires an artifact that loads the flexr gem; remove --standalone" if
        native && (generation[:standalone] || settings.key?(:target))
      unless Generator.new(spec, options: generation).generate.b == bytes
        detail = settings.empty? ? "" : " with the recorded generator arguments"
        raise CompileError, "artifact does not match a fresh static generation#{detail}"
      end

      parsed = CLI.read_spec(spec)
      backend = settings.fetch(:backend, parsed.config.fetch(:backend))
      compiled = CLI.compile(parsed, overrides: settings, retain_firstmatch_order: backend == :firstmatch)
      report = Skeleton.new(compiled, encoding: parsed.config.fetch(:encoding)).report
      contexts = parser_contexts(options)
      modes = settings[:target_ruby] ? %i[runtime standalone] : Skeleton::Verification::MODES
      modes += [:native] if native
      parity = Skeleton::Verification.new(spec, class_name: parsed.class_name, options: generation.except(:target), modes: modes)
                                     .compare(report.fetch(:cases), contexts: contexts)
      if settings[:target] == "js"
        require_relative "javascript/conformance"
        parity[:js] = JavaScript::Conformance.new(spec, options: generation).compare(report.fetch(:cases))
      end
      raise CompileError, "skeleton verification found mismatched token streams" if
        parity.fetch(:mismatches).any? || parity.dig(:js, :mismatches)&.any?
      if native && parity.dig(:native, :scanned).zero?
        raise CompileError, "native verification never called Flexr::Native::Table; " \
                            "flexr-native used the Ruby scanner for every skeleton input"
      end

      result = {
        schema: SCHEMA_VERSION, spec: spec, artifact: artifact, certify_arguments: selectors,
        generator_arguments: arguments,
        generator_inputs: input_paths(options).map { |path| { path: path, sha256: Digest::SHA256.file(path).hexdigest } },
        spec_digest: spec_digest(spec),
        artifact_digest: Digest::SHA256.hexdigest(bytes),
        payload_digest: metadata[%r{^(?:#|//) spec-digest: sha256:([0-9a-f]{64})$}, 1],
        flexr_version: VERSION, unicode_version: Unicode::VERSION,
        capabilities: Capabilities.derive(parsed, compiled, backend: backend, parser_contexts: !contexts.nil?).names.to_a,
        coverage: report.fetch(:coverage), parity: parity
      }
      if parsed.reject_states&.any?
        result[:unverified_states] = parsed.reject_states.sort.map do |state|
          { state: state, reason: "a rule in this state can call reject!" }
        end
      end
      if baseline
        require_relative "source/semantic_diff"
        require_relative "source/git_revision"
        revision = Source::GitRevision.read(spec, baseline)
        previous = CLI.read_spec(spec, revision.source)
        prior_backend = settings.fetch(:backend, previous.config.fetch(:backend))
        prior = CLI.compile(previous, overrides: settings, retain_firstmatch_order: prior_backend == :firstmatch)
        states = Source::SemanticDiff.new(diff_input(previous, prior, prior_backend), diff_input(parsed, compiled, backend),
                                          limit: options.max_dfa_states).states
        result[:baseline] = { commit: revision.commit, states: states.map { |state| CLI.diff_state_json(state) } }
      end
      result
    end
  end
end
