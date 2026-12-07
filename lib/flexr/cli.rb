# frozen_string_literal: true

require_relative "runtime" unless defined?(Flexr::Lexer)
require_relative "artifact_writer"
require_relative "generator"
require_relative "importer"
require_relative "options"

module Flexr
  module CLI
    COMMANDS = %w[generate check fix diff certify stats tokens dot explain trace skeleton bench import new lsp].freeze
    EXIT_OK = 0
    EXIT_FAILURE = 1
    EXIT_USAGE = 2

    module_function

    def run(argv, out: $stdout, err: $stderr, input: $stdin)
      args = argv.dup
      command = args.first == "export" || COMMANDS.include?(args.first) ? args.shift.to_sym : :generate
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
      spec = positionals.shift
      raise ArgumentError, "a SPEC.rb path is required" unless spec
      if command == :diff && !command_args[:base]
        command_args[:comparison] = positionals.shift
        raise ArgumentError, "a second SPEC.rb path is required for diff" unless command_args[:comparison]
      end
      raise ArgumentError, "unexpected argument: #{positionals.first}" unless positionals.empty?

      execute(command, spec, options, output, rule_number, benchmark_args, out, err, command_args: command_args, input: input)
    rescue ArgumentError => e
      err.puts "error: #{e.message}"
      return LSP.usage(err, status: EXIT_USAGE) if command == :lsp

      command == :new ? new_project_usage(err, status: EXIT_USAGE) : usage(err, status: EXIT_USAGE)
    rescue Flexr::Error, Errno::ENOENT, Errno::EACCES, SyntaxError => e
      err.puts render_error(e, options: options, path: spec,
                           normalize_source: command == :generate || (command == :check && options&.eval_mode))
      EXIT_FAILURE
    rescue StandardError => e
      err.puts "error: #{e.class}: #{e.message}"
      command == :diff ? EXIT_USAGE : EXIT_FAILURE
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
          raise ArgumentError, "--profile is only valid for generation" unless command == :generate

          options.set(:profile, Array(options.profile) << required_argument!(args, argument))
        when "--standalone"
          options.set(:standalone, true)
        when "--ruby-regexp"
          raise ArgumentError, "--ruby-regexp is only valid for generation" unless command == :generate

          options.set(:ruby_regexp, true)
        when "--isolate-runtime"
          raise ArgumentError, "--isolate-runtime is only valid for generation" unless command == :generate

          options.set(:isolate_runtime, true)
        when "--recognizer"
          raise ArgumentError, "--recognizer is only valid for generation" unless command == :generate

          options.set(:recognizer, true)
        when "--target-ruby"
          raise ArgumentError, "--target-ruby is only valid for generation" unless command == :generate

          options.set(:target_ruby, required_argument!(args, argument))
        when "--eval"
          raise ArgumentError, "#{command} requires a statically readable spec" if %i[fix diff export].include?(command)
          options.eval_mode = true
        when "--dry-run"
          raise ArgumentError, "--dry-run is only valid for fix" unless command == :fix
          options.dry_run = true
        when "--accept-changes"
          raise ArgumentError, "--accept-changes is only valid for fix" unless command == :fix
          command_args[:accept_changes] = true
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
          raise ArgumentError, "--base is only valid for diff" unless command == :diff
          command_args[:base] = required_argument!(args, argument)
        when "--target"
          raise ArgumentError, "--target is only valid for check or generation" unless %i[check generate].include?(command)

          value = required_argument!(args, argument)
          if command == :generate
            raise ArgumentError, "unsupported generation target: #{value.inspect}" unless value == "js"

            options.set(:target, value)
          else
            raise ArgumentError, "--target js is only valid for generation" if value == "js"

            options.target = value
          end
        when "--targets"
          raise ArgumentError, "--targets is only valid for the skeleton command" unless command == :skeleton

          targets = required_argument!(args, argument).split(",").map(&:strip).uniq
          raise ArgumentError, "unsupported skeleton targets: #{targets.join(',')}" if
            targets.empty? || !(targets - %w[ruby js]).empty?

          command_args[:targets] = targets.map(&:to_sym)
        when "--from"
          raise ArgumentError, "--from is only valid for import" unless command == :import
          options.import_format = required_argument!(args, argument).to_sym
        when "--to"
          raise ArgumentError, "--to is only valid for export" unless command == :export

          format = required_argument!(args, argument)
          Export.target(format)
          command_args[:export_target] = format
        when "--token-map"
          raise ArgumentError, "--token-map is only valid for export" unless command == :export

          command_args[:token_map] = required_argument!(args, argument)
        when "--rule"
          rule_number = Integer(required_argument!(args, argument), 10)
          raise ArgumentError, "--rule must be non-negative" if rule_number.negative?
        when "--portable"
          raise ArgumentError, "--portable is only valid for check" unless command == :check

          options.portable = true
        when "--grammar"
          raise ArgumentError, "--grammar is only valid for check" unless command == :check
          options.grammar = required_argument!(args, argument)
        when "--lrama-grammar"
          raise ArgumentError, "--lrama-grammar is only valid for generate, check, explain, or stats" unless
            %i[generate check explain stats].include?(command)

          options.set(:lrama_grammar, required_argument!(args, argument))
        when "--racc-grammar"
          raise ArgumentError, "--racc-grammar is only valid for generation or check" unless %i[generate check].include?(command)

          options.set(:racc_grammar, required_argument!(args, argument))
        when "--rbs"
          raise ArgumentError, "--rbs is only valid for generation" unless command == :generate

          options.set(:rbs, required_argument!(args, argument))
        when "--verify"
          raise ArgumentError, "--verify is only valid for the skeleton command" unless command == :skeleton
          command_args[:verify] = true
        when "--capabilities"
          raise ArgumentError, "--capabilities is only valid for explain" unless command == :explain

          command_args[:capabilities] = true
        when "--residuals"
          raise ArgumentError, "--residuals is only valid for explain or trace" unless %i[explain trace].include?(command)

          command_args[:residuals] = true
        when "--input", "--generated"
          raise ArgumentError, "#{argument} is only valid for the trace command" unless command == :trace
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
          raise ArgumentError, "#{argument} is only valid for the bench command" unless command == :bench
          benchmark_args.push(argument, required_argument!(args, argument))
        else
          raise ArgumentError, "unknown option: #{argument}"
        end
      end

      options.validate!
      raise ArgumentError, "skeleton requires static compilation; remove --eval" if command == :skeleton && options.eval_mode
      raise ArgumentError, "--targets requires --verify" if command_args[:targets] && !command_args[:verify]
      raise ArgumentError, "--lrama-grammar requires static check; remove --eval" if
        command == :check && options.lrama_grammar && options.eval_mode
      raise ArgumentError, "--racc-grammar requires static check; remove --eval" if
        command == :check && options.racc_grammar && options.eval_mode
      raise ArgumentError, "choose one parser grammar: --lrama-grammar or --racc-grammar" if
        options.lrama_grammar && options.racc_grammar
      raise ArgumentError, "choose --input or --input-file" if command_args.key?(:input) && command_args[:input_file]
      raise ArgumentError, "--generated requires --input or --input-file" if
        command_args[:generated] && !command_args.key?(:input) && !command_args[:input_file]
      [options, output, rule_number, benchmark_args, positionals, command_args]
    rescue ArgumentError => e
      raise e if e.message.start_with?("unsupported ", "--rule")

      raise ArgumentError, "invalid option value: #{e.message}"
    end

    def execute(command, spec, options, output, rule_number, benchmark_args, out, err, command_args: {}, input: $stdin)
      case command
      when :check
        check(spec, options, out)
      when :fix
        fix(spec, options, out, err, input: input, accept_changes: command_args[:accept_changes])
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
          print_input_trace(spec, options, command_args, out)
        else
          print_trace(spec, options, out, residuals: command_args[:residuals])
        end
      when :skeleton
        print_skeleton(spec, options, out, verify: command_args[:verify], targets: command_args.fetch(:targets, [:ruby]))
      when :bench
        run_benchmark(spec, options, benchmark_args, out)
      when :export
        export_spec(spec, options, output, command_args.fetch(:export_target, "rouge"), command_args[:token_map], out)
      when :import
        result = Importer.import(spec, from: options.import_format)
        result.warnings.each { |warning| err.puts "warning: #{warning}" }
        return EXIT_FAILURE unless result.complete?

        if output
          ArtifactWriter.write!(output, result.source, source_path: spec)
        else
          out.write(result.source)
        end
        EXIT_OK
      when :generate
        target = output || if options.overrides[:target] == "js"
          ArtifactWriter.default_javascript_path(spec)
        else
          ArtifactWriter.default_generated_path(spec)
        end
        Generator.new(spec, output: target, eval_mode: options.eval_mode,
                      options: options.generator_options).generate
        EXIT_OK
      end
    end

    def export_spec(spec, options, output, target_name, mapping_path, out)
      target = Export.target(target_name)
      ArtifactWriter.ensure_distinct!(spec, output) if output
      ArtifactWriter.ensure_distinct!(mapping_path, output) if output && mapping_path
      token_map = mapping_path ? JSON.parse(File.binread(mapping_path)) : {}
      parsed = read_spec(spec)
      backend = options.overrides.fetch(:backend, parsed.config.fetch(:backend))
      compiled = compile(parsed, overrides: options.overrides, retain_firstmatch_order: backend == :firstmatch)
      source = target.new(parsed, compiled: compiled, backend: backend, token_map: token_map, limit: options.max_dfa_states).generate
      if output
        ArtifactWriter.write!(output, source, source_path: spec)
      else
        out.write(source)
      end
      EXIT_OK
    rescue JSON::ParserError => e
      raise ArgumentError, "invalid token map: #{e.message}"
    end

    def print_diff(left_path, right_path, options, out, err, base: nil)
      require_relative "source/semantic_diff"

      path = base ? "#{base}:#{left_path}" : left_path
      require_relative "source/git_revision" if base
      previous = base ? read_spec(path, Source::GitRevision.read(left_path, base).source) : read_spec(path)
      left = diff_input(previous, options)
      path = right_path
      current = read_spec(path)
      right = diff_input(current, options)
      states = Source::SemanticDiff.new(left, right, limit: options.max_dfa_states).states
      if options.format == :json
        out.puts JSON.generate(states: states.map { |entry| diff_state_json(entry) })
      elsif options.format == :markdown
        require "stringio"
        out.puts "### Lexer behavior", ""
        states.each do |entry|
          report = StringIO.new
          print_diff_state(entry, report)
          result = entry.result
          [[result.left, previous, "left"], [result.right, current, "right"]].each do |match, spec, side|
            next unless match

            span = spec.rules.fetch(match.rule_index).span
            offset = spec.rule_file ? spec.rule_file.original_span(span).first : span.first
            source = spec.rule_file&.source || spec.source
            report.puts "  #{side} rule at line #{source.byteslice(0, offset).count("\n") + 1}"
          end
          report.string.each_line { |line| out.print "    ", line }
        end
      else
        states.each { |entry| print_diff_state(entry, out) }
      end
      diff_exit_status(states)
    rescue Flexr::Error, Errno::ENOENT, Errno::EACCES, SyntaxError => e
      err.puts render_error(e, options: options, path: path)
      EXIT_USAGE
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

    def print_diff_state(entry, out)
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

    def fix(spec, options, out, err, input:, accept_changes:)
      require_relative "source/fixes"
      path = File.realpath(spec)
      raise ArgumentError, "fix supports Ruby DSL files only" if [spec, path].any? { |file| File.extname(file) == ".flexr" }

      parsed = read_spec(path)
      compiled = compile(parsed, overrides: { warn_level: :all })
      edits = Source::Fixes.edits(parsed, compiled)
      fixed = Source::Fixes.apply(parsed.source, edits)
      if fixed != parsed.source
        proposed = Source::PrismReader.new(fixed, path: path).read
        status = verify_fix(parsed, compiled, proposed, compile(proposed), options.max_dfa_states, err)

        unless options.dry_run
          return status unless status == EXIT_OK || accept_changes || confirm_fix?(input, err)

          unchanged = File.realpath(spec) == path && File.binread(path) == parsed.source.b
          raise CompileError, "spec changed while preparing fixes: #{spec}" unless unchanged

          ArtifactWriter.write!(path, fixed)
        end
      end
      out.write(fixed) if options.dry_run
      EXIT_OK
    end

    def verify_fix(original, compiled, proposed, proposed_compiled, limit, err)
      require_relative "source/semantic_diff"

      left, right = [[original, compiled], [proposed, proposed_compiled]].map do |parsed, result|
        Source::SemanticDiff::Input.from_source(parsed: parsed, compiled: result, backend: parsed.config.fetch(:backend))
      end
      states = Source::SemanticDiff.new(left, right, limit: limit).states.reject { |entry| entry.result.status == :equal }
      unless states.empty?
        err.puts "Fix verification (left is the original spec and right is the proposed spec)"
        states.each { |entry| print_diff_state(entry, err) }
      end
      diff_exit_status(states)
    end

    def confirm_fix?(input, err)
      unless input.tty? && err.tty?
        err.puts "Review the proposed fix with --dry-run, then pass --accept-changes to apply it."
        return false
      end

      err.print "Apply the proposed fix? [y/N] "
      err.flush
      %w[y yes].include?(input.gets.to_s.b.strip.downcase)
    end

    def check(spec, options, out)
      compiled = if options.eval_mode
                   generator = Generator.new(spec, eval_mode: true, options: options.generator_options)
                   generator.generate
                   generator.diagnostics
                 else
                   parsed = read_spec(spec)
                   compile(parsed, overrides: options.overrides)
                 end
      diagnostics = (compiled.is_a?(Array) ? compiled : Array(compiled&.diagnostics)).dup
      if options.grammar
        require_relative "grammar"
        diagnostics.concat(Grammar.diagnostics(read_spec(spec), options.grammar))
      end
      diagnostics.concat(parser_context_diagnostics(parsed, compiled, options)) if options.lrama_grammar || options.racc_grammar
      diagnostics.select! do |diagnostic|
        options.warn_level == :all ||
          (options.warn_level == :default && diagnostic.severity != :info && diagnostic.code != "FLEXR-W016")
      end
      diagnostics.concat(emit_shorthand_suggestions(parsed)) if parsed && !parsed.rule_file && options.warn_level == :all
      if parsed && options.overrides.fetch(:backend, parsed.config[:backend]) != :firstmatch && options.warn_level != :none
        tables = parsed.config.dig(:options, :keyword_tables)
        diagnostics.concat(Automaton::KeywordTables.grouping_suggestions(compiled, tables))
      end
      if options.target == "3.0"
        diagnostics << Diagnostics.info(
          "FLEXR-I006", "v3.0 uses artifact schema 3 and runtime ABI 3; regenerate gem-backed lexers after upgrading",
          help: "standalone lexers embed their runtime; regenerate them to adopt v3.0 behavior (see docs/migration-v3.md)"
        )
      end
      portable = portability_diagnostics(parsed, compiled, options) if options.portable
      diagnostics.concat(portable) if portable
      set = DiagnosticSet.new
      diagnostics.each { |diagnostic| set << (parsed&.rule_file&.original_diagnostic(diagnostic) || diagnostic) }
      if options.format == :json
        out.puts set.render(format: :json)
      elsif !diagnostics.empty?
        out.puts set.render(format: :human, color: options.color, path: spec,
                            source: parsed&.rule_file&.source || diagnostic_source(spec, normalize: options.eval_mode))
      end
      return EXIT_FAILURE if options.warn_as_error && diagnostics.any?(&:warning?)
      return EXIT_FAILURE if portable&.any?(&:error?)

      EXIT_OK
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

    def emit_shorthand_suggestions(parsed)
      parsed.rules.filter_map do |rule|
        token = rule.emit_shorthand
        next unless token

        Diagnostics.info(
          "FLEXR-I004", "rule emits #{token.inspect} with unchanged matched text",
          location: rule.span, help: "use emit: #{token.inspect} on the rule"
        )
      end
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
      stats[:diagnostics] = Array(compiled.diagnostics).map { |diagnostic| (parsed.rule_file&.original_diagnostic(diagnostic) || diagnostic).to_h } if options.format == :json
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
            "#{description}#{channel_label(rule)}#{priority_label(rule)}#{next_byte_label(acceptance)}"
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
      mask = acceptance.end_anchor
      return " (lookahead)" if mask.is_a?(Automaton::Lookahead)
      return "" unless mask.is_a?(Integer)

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
        locations.each do |starting, ending|
          line = parsed.source.byteslice(0, starting).count("\n") + 1
          excerpt = parsed.source.byteslice(starting...ending).lines.first&.strip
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

    def print_input_trace(spec, options, trace_args, out)
      require_relative "trace"
      parsed = read_spec(spec)
      source = trace_args[:generated] ? generate(spec, options) : parsed.source
      scope = Module.new
      scope.module_eval(source, spec, 1)
      namespace = parsed.class_name.start_with?("::") ? Object : scope
      klass = parsed.class_name.split("::").reject(&:empty?).inject(namespace) { |parent, name| parent.const_get(name, false) }
      unless trace_args[:generated]
        options.overrides.each do |name, value|
          klass.public_send(name, value) if %i[backend token_kind accel].include?(name)
        end
        klass.__flexr_config.options.merge!(options.overrides.slice(:max_dfa_states, :warn_level))
        compiled = klass.compile!
        if options.warn_as_error
          diagnostic = Array(compiled.diagnostics).find do |item|
            item.warning? && (options.warn_level == :all || item.code != "FLEXR-W016")
          end
          raise CompileError.new(diagnostic.message, diagnostic: diagnostic) if diagnostic
        end
      end
      input = trace_args[:input_file] ? File.binread(trace_args[:input_file]) : trace_args.fetch(:input)
      trace = Trace.new(klass.new(input, filename: trace_args[:input_file]), residuals: trace_args[:residuals])
      trace.run
      out.puts(options.format == :json ? JSON.pretty_generate(steps: trace.steps) : trace.render)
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
      Generator.new(spec, eval_mode: options.eval_mode, options: options.generator_options).generate
    end

    def read_spec(spec, source = nil)
      file = nil
      ruby = Source.ruby_source(spec, source) { |rule_file| file = rule_file }
      parsed = Source::PrismReader.new(ruby, path: spec).read
      parsed.rule_file = file
      parsed
    rescue CompileError => e
      raise unless file

      raise file.original_error(e)
    end

    def compile(parsed, overrides: {}, residuals: false, retain_firstmatch_order: false)
      klass = Class.new(Flexr::Lexer)
      config = parsed.config
      klass.backend(overrides.fetch(:backend, config.fetch(:backend, :table)))
      klass.token_kind(overrides.fetch(:token_kind, config.fetch(:token_kind, :array)))
      klass.encoding(config.fetch(:encoding, Encoding::UTF_8))
      Array(config[:declared_tokens]).each { |token| klass.emits(token) }
      config_options = config.fetch(:options, {}).merge(overrides.slice(:allow_empty_match))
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
      raise unless parsed.rule_file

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
      normalize && File.extname(path) != ".flexr" ? source.gsub(/\r\n?/, "\n") : source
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
        return DiagnosticSet.new.tap { |set| diagnostics.each { |diagnostic| set << diagnostic } }.render(
          format: options&.format || :human, color: options&.color || :auto, source: source, path: path
        )
      end

      if options&.format == :json
        JSON.generate([{ code: "FLEXR-E000", severity: "error", message: error.message }])
      else
        "error: #{error.message}"
      end
    end

    def version(out)
      out.puts Flexr::VERSION
      EXIT_OK
    end

    def usage(out, status: EXIT_OK)
      out.puts <<~USAGE
        Usage: flexr [COMMAND] SPEC [options]
               flexr diff LEFT.rb RIGHT.rb [options]
               flexr diff --base REF SPEC.rb [--format markdown]
               flexr certify SPEC.rb --artifact LEXER.rb [--baseline REF] [--native] [-o FILE] [-- GENERATE-OPTIONS]
               flexr certify --verify FILE
               flexr new NAME --parser lrama|racc
               flexr export SPEC.rb --to rouge|textmate|monarch [options]
               flexr lsp (--spec SPEC.rb | --generated LEXER.rb) --token-map PATH

        Commands: generate, check, fix, diff, certify, stats, tokens, dot, explain, trace, skeleton, bench, import, new, lsp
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
              --eval
              --table-compression VALUE  none | rows | full
              --table-format VALUE       literal | packed
              --max-dfa-states N
          -W, --warn LEVEL           all | default | none
              --warn-as-error
              --color WHEN            auto | always | never
              --format FMT            human | json | lrama (tokens only) | markdown (diff only)
              --lrama-grammar PATH    Generate parser-state contexts or check their ambiguity
              --racc-grammar PATH     Same as --lrama-grammar for a Racc grammar
              --rbs PATH              write an RBS signature for the lexer (generate only)
              --grammar PATH          compare emits with grammar %token declarations (check only)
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
              --dry-run               print the fixed spec without writing (fix only)
              --accept-changes        apply changed or unverified fixes (fix only)
              --from oedipus_lex      read an oedipus_lex .rex file (import only)
              --to TARGET             rouge | textmate | monarch (export only)
              --token-map PATH       JSON mapping of token kinds and channels (export only)
      USAGE
      status
    end
  end
end
