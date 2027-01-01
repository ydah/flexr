# frozen_string_literal: true

require_relative "runtime" unless defined?(Flexr::Lexer)
require_relative "artifact_writer"
require_relative "generator"
require_relative "importer"
require_relative "options"

module Flexr
  module CLI
    COMMANDS = %w[generate check diff certify stats tokens dot explain trace skeleton bench import new lsp].freeze
    EXIT_OK = 0
    EXIT_FAILURE = 1
    EXIT_USAGE = 2

    module_function

    def run(argv, out: $stdout, err: $stderr, input: $stdin)
      args = argv.dup
      known = args.first == "export" || COMMANDS.include?(args.first)
      raise ArgumentError, unknown_command(args.first) if !known && args.first&.match?(/\A[a-z]+\z/i) && !File.exist?(args.first)

      command = known ? args.shift.to_sym : :generate
      if command == :lsp
        require_relative "lsp"
        return LSP.usage(out) if args.intersect?(%w[--help -h])

        return LSP.command(args, input: input, out: out, err: err)
      end
      if args.include?("--help") || args.include?("-h")
        return command == :new ? new_project_usage(out) : usage(out)
      end
      return version(out) if args.delete("--version")
      return new_project(args, out) if command == :new
      if command == :certify
        require_relative "certificate"
        return Certificate.run(args, out)
      end

      options, output, rule_number, benchmark_args, positionals, command_args = parse(args, command)
      raise ArgumentError, "lrama format is only valid for tokens" if options.format == :lrama && command != :tokens
      raise ArgumentError, "markdown format is only valid for diff" if options.format == :markdown && command != :diff
      raise ArgumentError, "github format is only valid for check" if options.format == :github && command != :check
      spec = positionals.shift
      raise ArgumentError, "a SPEC.flexr path is required" unless spec
      if command == :diff && !command_args[:base]
        command_args[:comparison] = positionals.shift
        raise ArgumentError, "a second SPEC.flexr path is required for diff" unless command_args[:comparison]
      end
      raise ArgumentError, "unexpected argument: #{positionals.first}" unless positionals.empty?

      execute(command, spec, options, output, rule_number, benchmark_args, out, err, command_args: command_args)
    rescue ArgumentError => e
      err.puts "error: #{e.message}"
      return LSP.usage(err, status: EXIT_USAGE) if command == :lsp

      command == :new ? new_project_usage(err, status: EXIT_USAGE) : usage(err, status: EXIT_USAGE)
    rescue Flexr::Error, Errno::ENOENT, Errno::EACCES, SyntaxError => e
      err.puts render_error(e, options: options, path: spec,
                           normalize_source: command == :generate)
      EXIT_FAILURE
    rescue StandardError => e
      err.puts "error: #{e.class}: #{e.message}"
      command == :diff ? EXIT_USAGE : EXIT_FAILURE
    end

    def unknown_command(name)
      "unknown command: #{name}#{suggestion(name, [*COMMANDS, 'export'])}"
    end

    def unknown_option(name)
      require "stringio"
      text = StringIO.new
      usage(text)
      "unknown option: #{name}#{suggestion(name, text.string.scan(/--[a-z][a-z-]+/).uniq)}"
    end

    def suggestion(name, known)
      similar = DidYouMean::SpellChecker.new(dictionary: known).correct(name).first if defined?(DidYouMean::SpellChecker)
      "; did you mean #{similar}?" if similar
    end

    def new_project(args, out)
      require "optparse"
      require_relative "project_template"

      parser = nil
      OptionParser.new do |options|
        options.require_exact = true
        options.on("--parser PARSER") do |value|
          raise ArgumentError, "--parser may only be given once" if parser

          parser = value
        end
      end.parse!(args)
      raise ArgumentError, "a project name is required" if args.empty?
      raise ArgumentError, "unexpected argument: #{args[1]}" if args.length > 1

      ProjectTemplate.create(args.first, parser: parser)
      out.puts "Created #{args.first} with #{parser}. See #{args.first}/README.md to get started."
      EXIT_OK
    rescue OptionParser::ParseError => e
      raise ArgumentError, e.message
    end

    def new_project_usage(out, status: EXIT_OK)
      out.puts "Usage: flexr new NAME --parser lrama|racc"
      out.puts "Create a calculator project in a new directory in the current directory."
      status
    end

    COMMAND_OPTIONS = {
      "--profile" => [%i[generate], "generation"],
      "--ruby-regexp" => [%i[generate], "generation"],
      "--isolate-runtime" => [%i[generate], "generation"],
      "--recognizer" => [%i[generate], "generation"],
      "--target-ruby" => [%i[generate], "generation"],
      "--rbs" => [%i[generate], "generation"],
      "--dts" => [%i[generate], "generation"],
      "--check" => [%i[generate export], "generation or export"],
      "--base" => [%i[diff], "diff"],
      "--target" => [%i[check generate], "check or generation"],
      "--targets" => [%i[skeleton], "the skeleton command"],
      "--verify" => [%i[skeleton], "the skeleton command"],
      "--from" => [%i[import], "import"],
      "--draft" => [%i[import], "import"],
      "--to" => [%i[export], "export"],
      "--token-map" => [%i[export], "export"],
      "--allow-unclosed" => [%i[export], "export"],
      "--portable" => [%i[check], "check"],
      "--grammar" => [%i[check], "check"],
      "--lrama-grammar" => [%i[generate check explain stats], "generate, check, explain, or stats"],
      "--racc-grammar" => [%i[generate check], "generation or check"],
      "--capabilities" => [%i[explain], "explain"],
      "--residuals" => [%i[explain trace], "explain or trace"],
      "--input" => [%i[trace], "the trace command"],
      "--generated" => [%i[trace], "the trace command"],
      "--baseline" => [%i[bench], "the bench command"],
      "--iterations" => [%i[bench], "the bench command"]
    }.freeze

    def parse(args, command)
      options = Options.default
      output = nil
      rule_number = nil
      benchmark_args = []
      positionals = []
      command_args = {}
      parsing_options = true

      until args.empty?
        argument = args.shift
        if parsing_options && argument == "--"
          parsing_options = false
          next
        end
        unless parsing_options && argument.start_with?("-")
          positionals << argument
          next
        end

        if (name, value = argument.match(/\A(--[a-z-]+)=(.*)\z/m)&.captures)
          argument = name
          args.unshift(value)
        end
        allowed, label = COMMAND_OPTIONS[argument]
        raise ArgumentError, "#{argument} is only valid for #{label}" if allowed && !allowed.include?(command)

        case argument
        when "-o", "--output"
          output = required_argument!(args, argument)
        when "-b", "--backend"
          options.set(:backend, required_argument!(args, argument).to_sym)
        when "--token-kind"
          options.set(:token_kind, required_argument!(args, argument).to_sym)
        when "--accel"
          options.set(:accel, required_argument!(args, argument).to_sym)
        when "--profile"
          options.set(:profile, Array(options.profile) << required_argument!(args, argument))
        when "--standalone"
          options.set(:standalone, true)
        when "--ruby-regexp"
          options.set(:ruby_regexp, true)
        when "--isolate-runtime"
          options.set(:isolate_runtime, true)
        when "--recognizer"
          options.set(:recognizer, true)
        when "--target-ruby"
          options.set(:target_ruby, required_argument!(args, argument))
        when "--eval"
          raise ArgumentError, "#{command} requires a statically readable spec; remove --eval" if %i[diff export].include?(command)
          raise ArgumentError, "#{command} requires static generation; remove --eval"
        when "--table-compression"
          options.set(:table_compression, required_argument!(args, argument).to_sym)
        when "--table-format"
          options.set(:table_format, required_argument!(args, argument).to_sym)
        when "--max-dfa-states"
          options.set(:max_dfa_states, Integer(required_argument!(args, argument), 10))
        when "-W", "--warn"
          options.set(:warn_level, required_argument!(args, argument).to_sym)
        when "--warn-as-error"
          options.warn_as_error = true
        when "--color"
          options.color = required_argument!(args, argument).to_sym
        when "--format"
          options.format = required_argument!(args, argument).to_sym
        when "--base"
          command_args[:base] = required_argument!(args, argument)
        when "--target"
          value = required_argument!(args, argument)
          if command == :generate
            raise ArgumentError, "unsupported generation target: #{value.inspect}" unless value == "js"

            options.set(:target, value)
          else
            raise ArgumentError, "--target js is only valid for generation" if value == "js"

            options.target = value
          end
        when "--targets"
          targets = required_argument!(args, argument).split(",").map(&:strip).uniq
          raise ArgumentError, "unsupported skeleton targets: #{targets.join(',')}" if
            targets.empty? || !(targets - %w[ruby js]).empty?

          command_args[:targets] = targets.map(&:to_sym)
        when "--draft"
          command_args[:draft] = true
        when "--from"
          options.import_format = required_argument!(args, argument).to_sym
        when "--to"
          format = required_argument!(args, argument)
          Export.target(format)
          command_args[:export_target] = format
        when "--token-map"
          command_args[:token_map] = required_argument!(args, argument)
        when "--allow-unclosed"
          command_args[:allow_unclosed] = true
        when "--rule"
          rule_number = Integer(required_argument!(args, argument), 10)
          raise ArgumentError, "--rule must be non-negative" if rule_number.negative?
        when "--portable"
          options.portable = true
        when "--grammar"
          options.grammar = required_argument!(args, argument)
        when "--lrama-grammar"
          options.set(:lrama_grammar, required_argument!(args, argument))
        when "--racc-grammar"
          options.set(:racc_grammar, required_argument!(args, argument))
        when "--rbs"
          options.set(:rbs, required_argument!(args, argument))
        when "--dts"
          options.set(:dts, required_argument!(args, argument))
        when "--check"
          command_args[:check] = true
        when "--verify"
          command_args[:verify] = true
        when "--capabilities"
          command_args[:capabilities] = true
        when "--residuals"
          command_args[:residuals] = true
        when "--input", "--generated"
          if argument == "--generated"
            command_args[:generated] = true
          else
            command_args[:input] = args.shift || raise(ArgumentError, "--input requires a value")
          end
        when "--input-file"
          value = required_argument!(args, argument)
          if command == :trace
            command_args[:input_file] = value
          elsif command == :bench
            benchmark_args.push(argument, value)
          else
            raise ArgumentError, "#{argument} is only valid for the trace or bench command"
          end
        when "--baseline", "--iterations"
          benchmark_args.push(argument, required_argument!(args, argument))
        else
          raise ArgumentError, unknown_option(argument)
        end
        raise ArgumentError, "#{argument} does not take a value" if name && args.first.equal?(value)
      end

      options.validate!
      raise ArgumentError, "--targets requires --verify" if command_args[:targets] && !command_args[:verify]
      raise ArgumentError, "choose one parser grammar: --lrama-grammar or --racc-grammar" if
        options.lrama_grammar && options.racc_grammar
      raise ArgumentError, "choose --input or --input-file" if command_args.key?(:input) && command_args[:input_file]
      raise ArgumentError, "--generated requires --input or --input-file" if
        command_args[:generated] && !command_args.key?(:input) && !command_args[:input_file]
      [options, output, rule_number, benchmark_args, positionals, command_args]
    rescue ArgumentError => e
      raise unless e.message.start_with?("invalid value")

      raise ArgumentError, "#{argument} requires an integer, not #{e.message[/".*"\z/m]}"
    end

    def execute(command, spec, options, output, rule_number, benchmark_args, out, err, command_args: {})
      case command
      when :check
        check(spec, options, out)
      when :diff
        print_diff(spec, command_args.fetch(:comparison, spec), options, out, err, base: command_args[:base])
      when :stats
        print_stats(spec, options, out)
      when :tokens
        parsed = read_spec(spec)
        tokens = Array(parsed.config[:declared_tokens])
        if options.format == :lrama
          require_relative "grammar"
          out.puts Grammar.declarations(tokens)
        else
          out.puts tokens.join(" ")
        end
        EXIT_OK
      when :dot
        print_dot(spec, options, out)
      when :explain
        print_explanation(spec, options, rule_number, out, residuals: command_args[:residuals],
                          capabilities: command_args[:capabilities] || options.lrama_grammar)
      when :trace
        if command_args.key?(:input) || command_args[:input_file]
          print_input_trace(spec, options, command_args, out, err)
        else
          print_trace(spec, options, out, residuals: command_args[:residuals])
        end
      when :skeleton
        print_skeleton(spec, options, out, verify: command_args[:verify], targets: command_args.fetch(:targets, [:ruby]))
      when :bench
        run_benchmark(spec, options, benchmark_args, out)
      when :export
        export_spec(spec, options, output, command_args.fetch(:export_target, "rouge"), command_args[:token_map], out,
                    allow_unclosed: command_args.fetch(:allow_unclosed, false), check: command_args[:check], err: err)
      when :import
        result = Importer.import(spec, from: options.import_format)
        result.warnings.each { |warning| err.puts "warning: #{warning}" }
        unless result.complete? || command_args[:draft]
          err.puts "error: the import is incomplete, so nothing was written; correct #{spec}, or add --draft to write the other rules"
          return EXIT_FAILURE
        end

        if output
          ArtifactWriter.write!(output, result.source, source_path: spec)
        else
          out.write(result.source)
        end
        result.complete? ? EXIT_OK : EXIT_FAILURE
      when :generate
        target = output || if options.overrides[:target] == "js"
          ArtifactWriter.default_javascript_path(spec)
        else
          ArtifactWriter.default_generated_path(spec)
        end
        generator = Generator.new(spec, output: target, options: options.generator_options, check: command_args[:check])
        generator.generate
        report_stale(generator.stale_outputs, err)
      end
    end

    def report_stale(paths, err)
      paths.each do |path|
        err.puts "error: #{path} #{File.exist?(path) ? 'is out of date' : 'does not exist'}; run the same command without --check"
      end
      paths.empty? ? EXIT_OK : EXIT_FAILURE
    end

    def export_spec(spec, options, output, target_name, mapping_path, out, allow_unclosed:, check:, err:)
      raise ArgumentError, "--check requires --output for export" if check && !output

      target = Export.target(target_name)
      ArtifactWriter.ensure_distinct!(spec, output) if output
      ArtifactWriter.ensure_distinct!(mapping_path, output) if output && mapping_path
      token_map = mapping_path ? JSON.parse(File.binread(mapping_path)) : {}
      parsed = read_spec(spec)
      backend = options.overrides.fetch(:backend, parsed.config.fetch(:backend))
      compiled = compile(parsed, overrides: options.overrides, retain_firstmatch_order: backend == :firstmatch)
      if backend != :firstmatch && parsed.config.fetch(:options)[:keyword_tables]
        require_relative "export/keyword_rules"
        keyword_types = Export::KeywordRules.types(parsed)
        parsed = Export::KeywordRules.expand(parsed, compiled)
        compiled = compile(parsed, overrides: options.overrides)
      end
      source = target.new(parsed, compiled: compiled, backend: backend, token_map: token_map, limit: options.max_dfa_states,
                                  keyword_types: keyword_types || [], allow_unclosed: allow_unclosed).generate
      return report_stale(ArtifactWriter.current?(output, source) ? [] : [output], err) if check

      if output
        ArtifactWriter.write!(output, source, source_path: spec)
      else
        out.write(source)
      end
      EXIT_OK
    rescue Export::Unsupported => e
      diagnostics = e.diagnostics.map { |item| parsed.rule_file.original_diagnostic(item) }
      raise Export::Unsupported, diagnostics
    rescue JSON::ParserError => e
      raise ArgumentError, "invalid token map: #{e.message}"
    end

    def print_diff(left_path, right_path, options, out, err, base: nil)
      require_relative "source/semantic_diff"

      path = base ? "#{base}:#{left_path}" : left_path
      require_relative "source/git_revision" if base
      # Windows treats the colon in a revision label as a file stream separator.
      previous = read_spec(left_path, base && Source::GitRevision.read(left_path, base).source)
      left = diff_input(previous, options)
      path = right_path
      current = read_spec(path)
      right = diff_input(current, options)
      states = Source::SemanticDiff.new(left, right, limit: options.max_dfa_states).states
      eof_changes = diff_eof_actions(previous, current)
      if options.format == :json
        out.puts JSON.generate(states: states.map { |entry| diff_state_json(entry).merge({ eof_action: eof_changes[entry.state] }.compact) })
      elsif options.format == :markdown
        require "stringio"
        out.puts "### Lexer behavior", ""
        states.each do |entry|
          report = StringIO.new
          print_diff_state(entry, report, eof_changes)
          result = entry.result
          [[result.left, previous, "left"], [result.right, current, "right"]].each do |match, spec, side|
            next unless match

            span = spec.rules.fetch(match.rule_index).span
            offset = spec.rule_file.original_span(span).first
            source = spec.rule_file.source
            report.puts "  #{side} rule at line #{source.byteslice(0, offset).count("\n") + 1}"
          end
          report.string.each_line { |line| out.print "    ", line }
        end
      else
        states.each { |entry| print_diff_state(entry, out, eof_changes) }
      end
      diff_exit_status(states)
    rescue Flexr::Error, Errno::ENOENT, Errno::EACCES, SyntaxError => e
      err.puts render_error(e, options: options, path: path)
      EXIT_USAGE
    end

    # The comparison covers rules only, so it reports a change in the source of these actions apart from the result.
    def diff_eof_actions(previous, current)
      left, right = [previous, current].map { |parsed| parsed.eof_action_sources.transform_values(&:first) }
      (left.keys | right.keys).reject { |state| left[state] == right[state] }.to_h do |state|
        change = left.key?(state) ? :changed : :added
        [state, right.key?(state) ? change : :removed]
      end
    end

    def diff_exit_status(states)
      return EXIT_FAILURE if states.any? { |entry| entry.result.status == :different }
      return EXIT_USAGE if states.any? { |entry| entry.result.status == :inconclusive }

      EXIT_OK
    end

    def diff_input(parsed, options)
      backend = options.overrides.fetch(:backend, parsed.config.fetch(:backend))
      compiled = compile(parsed, overrides: options.overrides, retain_firstmatch_order: backend == :firstmatch)
      Source::SemanticDiff::Input.from_source(parsed: parsed, compiled: compiled, backend: backend)
    end

    def diff_state_json(entry)
      result = entry.result
      values = { state: diff_json_name(entry.state), status: result.status }
      if (previous = entry.previous_token)
        values[:previous_token] = { kind: previous.kind }
        values[:previous_token][:token] = diff_json_name(previous.token) if previous.token
      end
      values[:reason] = result.reason if result.reason
      if result.input
        input = result.input.dup.force_encoding(Encoding::UTF_8)
        values.merge!(input: input.valid_encoding? ? input : input.bytes, offset: result.offset,
                      left: diff_match_json(result.left), right: diff_match_json(result.right))
      end
      values
    end

    def diff_match_json(match)
      return unless match

      effect = match.effect
      if effect
        operations = effect.state_operations.map { |operation, *arguments| [operation, *arguments.map { |target| diff_json_name(target) }] }
        effects = { action: effect.action, token: diff_json_name(effect.token), channel: diff_json_name(effect.channel),
                    state_operations: operations }
      end
      { rule: match.rule_index, length: match.length, effect: effects }
    end

    def diff_json_name(name)
      return unless name

      text = name.to_s
      utf8 = text.encode(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : text.bytes
    rescue EncodingError
      text.bytes
    end

    def print_diff_state(entry, out, eof_changes)
      result = entry.result
      name = entry.state.to_s
      name = name.inspect unless name.ascii_only? && /\A[a-zA-Z0-9_]+\z/.match?(name)
      previous = case entry.previous_token&.kind
      when :start then " at the start of input"
      when :token then " after #{entry.previous_token.token.inspect}"
      when :other then " after other tokens"
      end
      out.puts "state #{name}#{previous}:"
      if result.input
        out.puts "  #{result.input.inspect} at byte #{result.offset}"
        out.puts "  left  #{diff_match_description(result.left, result)}"
        out.puts "  right #{diff_match_description(result.right, result)}"
      elsif result.reason
        out.puts "  #{result.status} (#{result.reason})"
      else
        out.puts "  no change"
      end
      change = eof_changes[entry.state]
      out.puts "  note: <<EOF>> action #{change}, which is outside this comparison" if change
    end

    def diff_match_description(match, result)
      return "no match" unless match

      effect = match.effect
      text = result.input.byteslice(result.offset, match.length)
      description = case effect&.action
      when :emit then "#{effect.token.inspect}(#{text.inspect})"
      when :skip then "skip(#{text.inspect})"
      else "Ruby action on #{text.inspect}"
      end
      size = match.length == 1 ? "1 byte" : "#{match.length} bytes"
      fields = [size, "rule #{match.rule_index}"]
      fields << "channel #{effect.channel.inspect}" if effect&.channel
      effect&.state_operations&.each do |operation, argument|
        fields << (argument ? "#{operation} #{argument.inspect}" : operation.to_s)
      end
      "#{description} (#{fields.join(', ')})"
    end

    def check(spec, options, out)
      parsed = read_spec(spec)
      firstmatch = options.overrides.fetch(:backend, parsed.config[:backend]) == :firstmatch
      compiled = compile(parsed, overrides: options.overrides, retain_firstmatch_order: firstmatch)
      diagnostics = Array(compiled.diagnostics) + Source::ActionEffects.action_diagnostics(parsed) +
                    Source::ActionEffects.unentered_state_diagnostics(parsed) + parsed.rule_file.body_diagnostics +
                    parsed.rule_file.variable_diagnostics + parsed.rule_file.comment_diagnostics
      if options.grammar
        require_relative "grammar"
        diagnostics.concat(Grammar.diagnostics(parsed, options.grammar))
      end
      diagnostics.concat(parser_context_diagnostics(parsed, compiled, options)) if options.lrama_grammar || options.racc_grammar
      diagnostics.select! do |diagnostic|
        options.warn_level == :all ||
          (options.warn_level == :default && diagnostic.severity != :info && diagnostic.code != "FLEXR-W016")
      end
      if !firstmatch && options.warn_level != :none
        tables = parsed.config.dig(:options, :keyword_tables)
        diagnostics.concat(Automaton::KeywordTables.grouping_suggestions(compiled, tables))
      end
      if options.target == "3.0"
        diagnostics << Diagnostics.info(
          "FLEXR-I006", "v3.0 uses artifact schema 3 and runtime ABI 3; regenerate gem-backed lexers after upgrading",
          help: "standalone lexers embed their runtime; regenerate them to adopt v3.0 behavior (see docs/migration-v3.md)"
        )
      end
      diagnostics.concat(parsed.rule_file.syntax_diagnostics)
      diagnostics.concat(portability_diagnostics(parsed, compiled, options)) if options.portable
      set = DiagnosticSet.new
      parsed.rule_file.original_diagnostics(diagnostics).each { |diagnostic| set << diagnostic }
      if options.format == :json
        out.puts set.render(format: :json)
      elsif options.format == :github
        set.each { |diagnostic| out.puts github_annotation(diagnostic, parsed.rule_file.source, spec) }
      elsif !set.empty?
        out.puts set.render(format: :human, color: options.color, path: spec,
                            source: parsed.rule_file.source)
      end
      return EXIT_FAILURE if options.warn_as_error && set.any?(&:warning?)

      set.any_error? ? EXIT_FAILURE : EXIT_OK
    end

    def portability_diagnostics(parsed, compiled, options)
      require_relative "portability"

      backend = options.overrides.fetch(:backend, parsed.config.fetch(:backend)).to_sym
      diagnostics = Portability.new(parsed, compiled, backend: backend).diagnostics
      options.warn_level == :none ? diagnostics.select(&:error?) : diagnostics
    end

    def parser_context_diagnostics(parsed, compiled, options)
      require_relative "grammar/context_ambiguity"

      backend = options.overrides.fetch(:backend, parsed.config.fetch(:backend))
      input = Source::SemanticDiff::Input.from_source(parsed: parsed, compiled: compiled, backend: backend)
      rows, paths = if options.racc_grammar
        require_relative "grammar/racc"
        Grammar::Racc.read_with_paths(options.racc_grammar)
      else
        require_relative "grammar/lrama"
        Grammar::Lrama.read_with_paths(options.lrama_grammar)
      end
      Grammar::ContextAmbiguity.diagnostics(input, rows, paths, limit: options.max_dfa_states)
    end

    def print_stats(spec, options, out)
      parsed = read_spec(spec)
      compiled = compile(parsed, overrides: options.overrides)
      stats = compiled.stats.transform_keys(&:to_s).transform_values do |stat|
        stat.merge(table_cells: stat[:states] * stat[:classes])
      end
      compiled.machines.each do |state_name, machine|
        dfa = machine.dfa
        stat = stats.fetch(state_name.to_s)
        stat[:table_entries] = dfa.transitions.sum { |row| row.compact.length }
        stat[:acceleration_regions] = Automaton::Accel.extract(dfa).length
      end
      stats = { states: stats } if stats.key?("capabilities")
      stats[:capabilities] = lexer_capabilities(parsed, compiled, options).names.to_a
      stats[:diagnostics] = parsed.rule_file.original_diagnostics(Array(compiled.diagnostics)).map(&:to_h) if options.format == :json
      out.puts JSON.pretty_generate(stats)
      EXIT_OK
    end

    def print_dot(spec, options, out)
      parsed = read_spec(spec)
      compiled = compile(parsed, overrides: options.overrides)
      out.puts "digraph flexr {"
      labels = keyword_table_labels(parsed.config)
      labels.concat(backup_labels(compiled)) if dfa_backend?(parsed, options)
      out.puts "  graph [label=#{dot_quote(labels.join("\n"))}];" unless labels.empty?
      compiled.machines.each do |state_name, machine|
        dfa = machine.dfa
        accelerated_states = Automaton::Accel.extract(dfa).to_h { |region| [region.state, true] }
        dfa.transitions.each_index do |state|
          node_name = "#{state_name}_#{state}"
          node = dot_quote(node_name)
          accepting = !dfa.accepts[state].empty?
          label = dfa.accepts[state].map do |acceptance|
            rule = compiled.rules.fetch(acceptance.rule_index)
            pattern = rule.patterns.fetch(acceptance.pattern_index)
            description = pattern.is_a?(Pattern) ? "#{rule.index} #{pattern.inspect}" : rule.index
            "#{description}#{channel_label(rule)}#{priority_label(rule)}#{' (line start)' if acceptance.bol_only}#{next_byte_label(acceptance)}"
          end.uniq.join(",")
          label = "#{node_name}\naccept=#{label}" unless label.empty?
          attributes = dot_node_attributes(label, accepting: accepting, accelerated: accelerated_states[state])
          out.puts "  #{node} [#{attributes}];"
          dfa.transitions[state].compact.uniq.each do |destination|
            out.puts "  #{node} -> #{dot_quote("#{state_name}_#{destination}")};"
          end
        end
      end
      out.puts "}"
      EXIT_OK
    end

    def next_byte_label(acceptance)
      return unless acceptance.end_anchor
      return " (lookahead)" if acceptance.end_anchor.is_a?(Automaton::Lookahead)

      mask = Automaton::EndContext.mask(acceptance.end_anchor)
      names = []
      names << "EOF" if mask.anybits?(Automaton::EndContext::EOF)
      names << "LF" if mask.anybits?(Automaton::EndContext::LF)
      names << "byte other than LF" if mask.anybits?(Automaton::EndContext::OTHER)
      " (next = #{names.join(' or ')})"
    end

    def dot_node_attributes(label, accepting:, accelerated:)
      attributes = { shape: accepting ? "doublecircle" : "circle", label: dot_quote(label) }
      if accepting
        attributes[:color] = dot_quote("#2E7D32")
        attributes[:penwidth] = 2
      end
      if accelerated
        attributes[:color] = dot_quote("#D97706")
        attributes[:style] = "filled"
        attributes[:fillcolor] = dot_quote("#FEF3C7")
      end
      attributes.map { |name, value| "#{name}=#{value}" }.join(", ")
    end

    def dot_quote(value)
      escaped = value.to_s.each_char.with_object(+'') do |character, result|
        result << case character
                  when "\\" then "\\\\"
                  when '"' then '\\"'
                  when "\n" then "\\n"
                  when "\r" then "\\r"
                  else character
                  end
      end
      "\"#{escaped}\""
    end

    def print_trace(spec, options, out, residuals: false)
      parsed = read_spec(spec)
      compiled = compile(parsed, overrides: options.overrides, residuals: residuals)
      out.puts keyword_table_labels(parsed.config)
      out.puts backup_labels(compiled) if dfa_backend?(parsed, options)
      compiled.machines.each do |state_name, machine|
        dfa = machine.dfa
        out.puts "state #{state_name} start=#{dfa.start} classes=#{dfa.class_count}"
        dfa.transitions.each_index do |state|
          accepts = dfa.accepts[state].map do |acceptance|
            [acceptance.rule_index, acceptance.pattern_index, acceptance.bol_only, acceptance.end_anchor]
          end
          transitions = dfa.transitions[state].each_with_index.filter_map do |destination, class_id|
            destination && [class_id, destination]
          end
          channels = dfa.accepts[state].map(&:rule_index).uniq.filter_map do |index|
            channel = channel_label(compiled.rules.fetch(index))
            "#{index}#{channel}" if channel
          end
          labels = " channels=[#{channels.join(', ')}]" unless channels.empty?
          labels = "#{labels} residuals=[#{Automaton::DerivativeResiduals.render(machine.residuals.describe(state))}]" if machine.residuals
          out.puts "  #{state}: accepts=#{accepts.inspect} transitions=#{transitions.inspect}#{labels}"
        end
      end
      EXIT_OK
    end

    def print_explanation(spec, options, rule_number, out, residuals: false, capabilities: false)
      parsed = read_spec(spec)
      rules = parsed.rules
      rules = rules.select { |rule| rule.index == rule_number } if rule_number
      raise ArgumentError, "rule not found: #{rule_number}" if rules.empty? && rule_number

      compiled = compile(parsed, overrides: options.overrides, residuals: residuals) if
        capabilities || residuals || (!rule_number && dfa_backend?(parsed, options))
      out.puts(rules.flat_map do |rule|
        ["rule #{rule.index}#{channel_label(rule)}#{priority_label(rule)}: #{rule.patterns.inspect}", *lazy_lowering_labels(rule)]
      end)
      emitted = rules.filter_map do |rule|
        rule.action[1] if !rule.channel && rule.action.is_a?(Array) && rule.action.first == :emit
      end
      out.puts keyword_table_labels(parsed.config, among: emitted)
      out.puts backup_labels(compiled) if compiled && !rule_number && dfa_backend?(parsed, options)
      print_residuals(compiled, rule_number, out) if residuals && compiled
      print_capabilities(parsed, compiled, options, out) if capabilities
      EXIT_OK
    end

    def lexer_capabilities(parsed, compiled, options)
      backend = options.overrides.fetch(:backend, parsed.config.fetch(:backend))
      if options.lrama_grammar
        require_relative "grammar/lrama"
        Grammar::Lrama.read(options.lrama_grammar)
      end
      Capabilities.derive(parsed, compiled, backend: backend, parser_contexts: !options.lrama_grammar.nil?)
    end

    def print_capabilities(parsed, compiled, options, out)
      capabilities = lexer_capabilities(parsed, compiled, options)
      backend = options.overrides.fetch(:backend, parsed.config.fetch(:backend))
      out.puts "Capabilities"
      capabilities.evidence.each do |name, locations|
        if locations.empty?
          detail = if %i[longest firstmatch].include?(name)
            "backend #{backend.inspect}"
          elsif name == :parser_contexts
            options.lrama_grammar
          end
          out.puts [name, detail].compact.join("  ")
          next
        end
        source = parsed.rule_file.source
        locations.each do |span|
          starting, ending = parsed.rule_file.original_span(span)
          line = source.byteslice(0, starting).count("\n") + 1
          excerpt = source.byteslice(starting...ending).lines.first&.strip
          out.puts "#{name}  #{parsed.path}:#{line}  #{excerpt}"
        end
        out.puts "  incremental reuse needs `pure_actions: true`; parallel_tokens scans serially" if name == :opaque_actions
      end
    end

    def dfa_backend?(parsed, options)
      options.overrides.fetch(:backend, parsed.config[:backend]) != :firstmatch
    end

    def backup_labels(compiled)
      compiled.machines.map do |state, machine|
        backup = Automaton::Analysis.backup(machine.dfa)
        bytes = backup.maximum_bytes
        length = if bytes
          "#{bytes} #{bytes == 1 ? 'byte' : 'bytes'}"
        else
          "unbounded"
        end
        "state #{state.inspect}: maximum DFA backup: #{length}"
      end
    end

    def print_residuals(compiled, rule_number, out)
      compiled.machines.each do |state_name, machine|
        next unless machine.residuals

        machine.dfa.states.times do |state|
          entries = machine.residuals.describe(state, rule: rule_number)
          next if entries.empty?

          out.puts "state #{state_name} DFA #{state}: #{Automaton::DerivativeResiduals.render(entries)}"
        end
      end
    end

    def lazy_lowering_labels(rule)
      rule.patterns.grep(::Regexp).filter_map do |regexp|
        encoding = regexp.encoding == Encoding::BINARY ? Encoding::BINARY : Encoding::UTF_8
        ast = Regexp::Parser.new(regexp.source, options: regexp.options, encoding: encoding).parse
        lowering = Regexp::AST.lazy_lowering(ast)
        "  #{regexp.inspect} lowered to #{lowering}" if lowering
      rescue CompileError
        nil
      end
    end

    def channel_label(rule)
      " channel=#{rule.channel.inspect}" if rule.channel
    end

    def priority_label(rule)
      priority = rule.priority.to_i
      priority.zero? ? "" : " (priority #{priority})"
    end

    def keyword_table_labels(config, among: nil)
      config.fetch(:options, {}).fetch(:keyword_tables, {}).filter_map do |type, table|
        next if among && !among.include?(type)

        entries = table.map { |word, (token, _)| "#{word.inspect} => #{token.inspect}" }
        "keywords among #{type.inspect} (#{entries.join(', ')})"
      end
    end

    def print_input_trace(spec, options, trace_args, out, err)
      require_relative "trace"
      parsed = read_spec(spec)
      source = trace_args[:generated] ? generate(spec, options) : parsed.source
      klass = Source.load_lexer(source, parsed.class_name, path: spec)
      unless trace_args[:generated]
        options.overrides.each do |name, value|
          klass.public_send(name, value) if %i[backend token_kind accel].include?(name)
        end
        klass.__flexr_config.options.merge!(options.overrides.slice(:max_dfa_states, :warn_level))
        klass.compile!
        if options.warn_as_error
          diagnostic = parsed.rule_file.rule_diagnostics(Array(compile(parsed, overrides: options.overrides).diagnostics)).find do |item|
            item.warning? && (options.warn_level == :all || item.code != "FLEXR-W016")
          end
          raise CompileError.new(diagnostic.message, diagnostic: diagnostic) if diagnostic
        end
      end
      input = trace_args[:input_file] ? File.binread(trace_args[:input_file]) : trace_args.fetch(:input)
      input = input.dup.force_encoding(Encoding::UTF_8) if klass.__flexr_config.encoding == Encoding::UTF_8
      trace = Trace.new(klass.new(input, filename: trace_args[:input_file]), residuals: trace_args[:residuals])
      render = -> { out.puts(options.format == :json ? JSON.pretty_generate(steps: trace.steps) : trace.render) }
      begin
        trace.run
      rescue StandardError => e
        render.call unless trace.steps.empty?
        raise unless e.is_a?(ArgumentError)

        # The caller treats this class as wrong command options, but here an action raised it.
        err.puts "error: #{e.class}: #{e.message}"
        return EXIT_FAILURE
      end
      render.call
      EXIT_OK
    end

    def print_skeleton(spec, options, out, verify:, targets: [:ruby])
      require_relative "skeleton"
      parsed = read_spec(spec)
      compiled = compile(parsed, overrides: options.overrides)
      report = Skeleton.new(compiled, encoding: parsed.config.fetch(:encoding)).report
      if verify && targets.include?(:ruby)
        require_relative "skeleton/verification"
        report[:verification] = Skeleton::Verification.new(
          spec, class_name: parsed.class_name, options: options.generator_options
        ).compare(report.fetch(:cases))
      end
      if verify && targets.include?(:js)
        require_relative "javascript/conformance"
        report[:target_verification] = JavaScript::Conformance.new(spec, options: options.generator_options)
                                                              .compare(report.fetch(:cases))
      end
      out.puts(options.format == :json ? JSON.pretty_generate(report) : Skeleton.human(report))
      mismatches = report.dig(:verification, :mismatches).to_a + report.dig(:target_verification, :mismatches).to_a
      mismatches.any? ? EXIT_FAILURE : EXIT_OK
    end

    def run_benchmark(spec, options, benchmark_args, out)
      require_relative "../../benchmark/run"
      args = ["--spec", spec, *benchmark_args]
      args << "--json" if options.format == :json
      Flexr::Benchmarking.run(args, out: out, err: $stderr)
    end

    def generate(spec, options)
      Generator.new(spec, options: options.generator_options).generate
    end

    def read_spec(spec, source = nil)
      Source.read(spec, source)
    end

    def compile(parsed, overrides: {}, residuals: false, retain_firstmatch_order: false)
      klass = Class.new(Flexr::Lexer)
      config = parsed.config
      klass.backend(overrides.fetch(:backend, config.fetch(:backend, :table)))
      klass.token_kind(overrides.fetch(:token_kind, config.fetch(:token_kind, :array)))
      klass.encoding(config.fetch(:encoding, Encoding::UTF_8))
      Array(config[:declared_tokens]).each { |token| klass.emits(token) }
      config_options = config.fetch(:options, {}).merge(overrides.slice(:allow_empty_match))
      klass.option(:reject) if parsed.uses_reject
      klass.__flexr_config.options.merge!(config_options.slice(:keyword_tables, :shortest_states, :max_backreference_expansion))
      klass.indentation(**config_options[:indentation]) if config_options[:indentation]
      config_options.slice(*Configuration::BOOLEAN_OPTIONS).each do |name, value|
        klass.option(name) if value
      end
      klass.__flexr_config.options[:max_dfa_states] = overrides[:max_dfa_states] if overrides[:max_dfa_states]
      klass.__flexr_config.options[:warn_level] = overrides[:warn_level] if overrides[:warn_level]
      accel = overrides.fetch(:accel, config_options[:accel])
      klass.accel(accel) if accel
      parsed.states.each do |name, value|
        klass.state(name, inclusive: value[:inclusive]) { nil } unless name.to_sym == :initial
        klass.__flexr_states.fetch(name.to_sym).location = value[:location]
      end
      parsed.rules.each { |rule| klass.__flexr_add_generated_rule(rule.to_h) }
      return Automaton::Compiler.new(klass.__flexr_spec, construction: :derivative, retain_residuals: true).compile if residuals
      return Automaton::Compiler.new(klass.__flexr_spec, retain_firstmatch_order: true).compile if retain_firstmatch_order

      klass.compile!
    rescue CompileError => e
      e.diagnostic.location ||= parsed.rules.find(&:rejects)&.span if e.diagnostic&.code == "FLEXR-E013"
      raise parsed.rule_file.original_error(e)
    end

    def required_argument!(args, option)
      value = args.shift
      raise ArgumentError, "#{option} requires a value" if value.nil? || value.start_with?("-")

      value
    end

    def diagnostic_source(path, normalize: false, max_bytes: nil)
      return unless path

      source = File.binread(path, max_bytes && (max_bytes + 1))
      return if max_bytes && source.bytesize > max_bytes

      source.force_encoding(Encoding::UTF_8)
      normalize && !Source.rule_file?(path) ? source.gsub(/\r\n?/, "\n") : source
    rescue SystemCallError, IOError
      nil
    end

    def render_error(error, options: nil, path: nil, normalize_source: false)
      if error.respond_to?(:diagnostic) && error.diagnostic
        if error.is_a?(LexError) || (error.is_a?(Error) && error.byte_pos)
          path = error.filename
          normalize_source = false
          # shortcut: omit input excerpts above 64 KiB; use bounded line reads if larger inputs need excerpts.
          max_bytes = 64 * 1024
        end
        source = diagnostic_source(path, normalize: normalize_source, max_bytes: max_bytes) if
          error.diagnostic.location && options&.format != :json
        diagnostics = error.respond_to?(:diagnostics) ? error.diagnostics : [error.diagnostic]
        return diagnostics.map { |diagnostic| github_annotation(diagnostic, source, path) } if options&.format == :github

        return DiagnosticSet.new.tap { |set| diagnostics.each { |diagnostic| set << diagnostic } }.render(
          format: options&.format || :human, color: options&.color || :auto, source: source, path: path
        )
      end

      message = error.message
      message = message.sub(/(?: @ \w+)? - /, ": ") if error.is_a?(SystemCallError)
      if options&.format == :json
        JSON.generate([{ code: "FLEXR-E000", severity: "error", message: message }])
      elsif options&.format == :github
        github_annotation(Diagnostics.error("FLEXR-E000", message), nil, path)
      else
        "error: #{message}"
      end
    end

    # A GitHub Actions workflow command, which shows the diagnostic on its line in a pull request.
    def github_annotation(diagnostic, source, path)
      fields = { file: path }
      if source && diagnostic.location in [Integer => first, Integer]
        before = source.byteslice(0, first).scrub
        fields = fields.merge(line: before.count("\n") + 1, col: before.length - (before.rindex("\n") || -1))
      end
      properties = fields.merge(title: diagnostic.code).compact.map do |name, value|
        "#{name}=#{value.to_s.gsub(/[%\r\n:,]/) { |character| format('%%%02X', character.ord) }}"
      end
      text = [diagnostic.message, ("help: #{diagnostic.help}" if diagnostic.help), ("note: #{diagnostic.note}" if diagnostic.note)]
      level = %i[error warning].include?(diagnostic.severity) ? diagnostic.severity : :notice
      "::#{level} #{properties.join(',')}::#{text.compact.join("\n").gsub(/[%\r\n]/) { |character| format('%%%02X', character.ord) }}"
    end

    def version(out)
      out.puts Flexr::VERSION
      EXIT_OK
    end

    def usage(out, status: EXIT_OK)
      out.puts <<~USAGE
        Usage: flexr [COMMAND] SPEC [options]
               flexr diff LEFT.flexr RIGHT.flexr [options]
               flexr diff --base REF SPEC.flexr [--format markdown]
               flexr certify SPEC.flexr --artifact LEXER.rb [--baseline REF] [--native] [-o FILE] [-- GENERATE-OPTIONS]
               flexr certify --verify FILE
               flexr new NAME --parser lrama|racc
               flexr export SPEC.flexr --to rouge|textmate|monarch [options]
               flexr lsp (--spec SPEC.flexr | --generated LEXER.rb) --token-map PATH

        Commands: generate, check, diff, certify, stats, tokens, dot, explain, trace, skeleton, bench, import, new, lsp
        Options:
          -o, --output PATH          generated output path
          -b, --backend NAME         table | direct | firstmatch | auto
              --token-kind KIND      array | struct | yield
              --accel MODE            auto | strscan | regexp | none
              --profile GLOB          Tune generated DFA scanning from corpus files (repeatable)
              --standalone
              --ruby-regexp           Generate a standalone first-match StringScanner lexer
              --isolate-runtime       Give a standalone lexer its own runtime namespace
              --recognizer            Generate a standalone byte recognizer
              --target-ruby VERSION   Generate standalone Ruby for 3.0 or 2.5
              --table-compression VALUE  none | rows | full
              --table-format VALUE       literal | packed
              --max-dfa-states N
          -W, --warn LEVEL           all | default | none
              --warn-as-error
              --color WHEN            auto | always | never
              --format FMT            human | json | github (check only) | lrama (tokens only) | markdown (diff only)
              --lrama-grammar PATH    Generate parser-state contexts or check their ambiguity
              --racc-grammar PATH     Same as --lrama-grammar for a Racc grammar
              --rbs PATH              write an RBS signature for the lexer (generate only)
              --dts PATH              write TypeScript declarations for a --target js lexer (generate only)
              --check                 fail if a generated file is missing or out of date; write nothing (generate and export)
              --grammar PATH          compare emits with the tokens of a yacc or Racc grammar (check only)
              --input STRING          trace input (executes SPEC actions)
              --input-file PATH       trace or benchmark input
              --generated             trace generated scanner
              --capabilities          show lexer capabilities and their source locations (explain only)
              --residuals             show remaining DFA expressions (explain or trace)
              --verify                verify skeleton across all modes (executes SPEC actions)
              --targets LIST          ruby,js: targets to verify with skeleton --verify (js requires Node.js)
              --target js             generate an ECMAScript module (generation only)
              --target 3.0            report migration requirements (static check only)
              --portable              list constructs that non-Ruby targets cannot reproduce (check only)
              --from oedipus_lex      read an oedipus_lex .rex file (import only)
              --draft                 write an incomplete result; its untranslated actions raise (import only)
              --to TARGET             rouge | textmate | monarch (export only)
              --token-map PATH       JSON mapping of token kinds and channels (export only)
              --allow-unclosed        let an editor color an unclosed block to the end of the file (export only)
      USAGE
      status
    end
  end
end
