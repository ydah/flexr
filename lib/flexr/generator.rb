# frozen_string_literal: true

require "digest"
require_relative "runtime" unless defined?(Flexr::Lexer)
require_relative "artifact_writer"
require_relative "capabilities"
require_relative "codegen"
require_relative "source"

module Flexr
  class Generator
    attr_reader :diagnostics, :portability

    INLINE_EMIT = /\Aemit(?:\s+(.+?))?\z/
    INLINE_EMIT_ARGUMENTS = /\A(?::[A-Za-z_]\w*|true|false|nil|-?\d+(?:\.\d+)?|"(?:\\.|[^"])*"|'(?:\\.|[^'])*'|text(?:\.(?:to_f|to_i|bytesize|byteslice\([^()\n]+\)))?|lineno|line)(?:\s*,\s*(?::[A-Za-z_]\w*|true|false|nil|-?\d+(?:\.\d+)?|"(?:\\.|[^"])*"|'(?:\\.|[^'])*'|text(?:\.(?:to_f|to_i|bytesize|byteslice\([^()\n]+\)))?|lineno|line))*\z/

    BATCH_EMISSION = /\Aemit :([A-Za-z_]\w*)(?:,\s*(text|true|false|nil|text\.to_f|text\.to_i|text\.byteslice\(1\.\.\.-1\)))?\z/
    BATCH_VALUES = {
      nil => [:text], "text" => [:text], "true" => [:literal, true], "false" => [:literal, false], "nil" => [:literal, nil],
      "text.to_f" => [:float], "text.to_i" => [:integer], "text.byteslice(1...-1)" => [:interior]
    }.transform_values(&:freeze).freeze

    RUNTIME_SOURCES = %w[
      version.rb errors.rb diagnostics.rb action_resolver.rb configuration.rb ir.rb
      unicode/version.rb automaton/types.rb automaton/dfa.rb automaton/accel.rb
      runtime/record.rb runtime/location.rb runtime/token.rb runtime/push.rb runtime/buffer.rb runtime/errors.rb
      runtime/interpreter.rb runtime/recognizer.rb runtime/core.rb runtime/checkpoint.rb dsl.rb lexer.rb generated.rb
    ].freeze

    DFA_ERROR_RUNTIME_SOURCES = %w[automaton/utf8.rb runtime/error_continuation.rb].freeze
    INCREMENTAL_RUNTIME_SOURCES = %w[runtime/boundary.rb runtime/relex_scanner.rb runtime/incremental.rb].freeze
    TOKEN_TAPE_RUNTIME_SOURCES = %w[token_tape.rb].freeze
    PARALLEL_RUNTIME_SOURCES = %w[runtime/parallel_plan.rb runtime/parallel.rb].freeze

    MATCHER_RUNTIME_SOURCES = %w[
      regexp/ast.rb regexp/parser.rb regexp/unsupported.rb
      unicode/utf8_splitter.rb unicode/data/properties.rb unicode/data/case_folding.rb
      unicode/property.rb unicode/reference_regexp.rb unicode/case_fold.rb regexp/matcher.rb automaton/reference_dfa.rb
    ].freeze

    def initialize(path, output: nil, eval_mode: false, options: {})
      @path = path
      @output = output
      @eval_mode = eval_mode
      @options = options
      @diagnostics = []
    end

    def generate
      return generate_javascript if @options[:target].to_s == "js"
      raise ArgumentError, "--profile requires static generation; remove --eval" if @eval_mode && @options[:profile]
      raise ArgumentError, "choose one parser grammar: --lrama-grammar or --racc-grammar" if
        @options[:lrama_grammar] && @options[:racc_grammar]
      raise ArgumentError, "--racc-grammar requires static generation; remove --eval" if @eval_mode && @options[:racc_grammar]
      raise ArgumentError, "--rbs requires static generation; remove --eval" if @eval_mode && @options[:rbs]

      ArtifactWriter.ensure_distinct!(@path, @output) if @output
      grammar = @options[:lrama_grammar] || @options[:racc_grammar]
      ArtifactWriter.ensure_distinct!(grammar, @output) if @output && grammar
      ensure_distinct_signature!(grammar)
      @legacy_ruby = legacy_target
      # Keep generated source stable when a checkout presents the spec with
      # Windows line endings. All offsets consumed by the parser and
      # passthrough writer are relative to this normalized source.
      source = File.binread(@path).gsub(/\r\n?/, "\n").force_encoding(Encoding::UTF_8)
      result = if @eval_mode
        generate_from_runtime(source)
      else
        parsed = Source::PrismReader.new(source, path: @path).read
        validate_legacy_source!(parsed) if @legacy_ruby
        generate_static(parsed)
      end
      result = @legacy_ruby.artifact(result, path: @path) if @legacy_ruby
      ArtifactWriter.write!(@output, result, source_path: @path) if @output
      write_signature(parsed) if @options[:rbs]
      result
    end

    private

    def ensure_distinct_signature!(grammar)
      return unless (signature = @options[:rbs])

      [@path, grammar].compact.each { |input| ArtifactWriter.ensure_distinct!(input, signature) }
      raise ArgumentError, "--rbs and the generated lexer must use different paths" if
        @output && File.expand_path(signature) == File.expand_path(@output)
    end

    def write_signature(parsed)
      require_relative "source/signature"
      ArtifactWriter.write!(@options[:rbs], Source::Signature.render(parsed), source_path: @path)
    end

    JAVASCRIPT_INCOMPATIBLE_OPTIONS = %i[standalone target_ruby profile lrama_grammar racc_grammar rbs].freeze
    private_constant :JAVASCRIPT_INCOMPATIBLE_OPTIONS

    def generate_javascript
      raise ArgumentError, "--target js requires static generation; remove --eval" if @eval_mode
      JAVASCRIPT_INCOMPATIBLE_OPTIONS.each do |name|
        raise ArgumentError, "--target js cannot be combined with --#{name.to_s.tr('_', '-')}" if @options[name]
      end

      require_relative "javascript"
      ArtifactWriter.ensure_distinct!(@path, @output) if @output
      source = File.binread(@path).gsub(/\r\n?/, "\n").force_encoding(Encoding::UTF_8)
      parsed = Source::PrismReader.new(source, path: @path).read
      compiled = compile_parsed(parsed)
      @diagnostics = Array(compiled.diagnostics)
      validate_diagnostics!(compiled)
      portability = @portability = Portability.new(parsed, compiled, backend: effective_backend(parsed))
      blockers = portability.diagnostics.select(&:error?)
      unless blockers.empty?
        diagnostic = blockers.first.dup
        count = blockers.length == 1 ? "1 blocker" : "#{blockers.length} blockers"
        diagnostic.note = "#{count} found; run `flexr check --portable` to list them"
        raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
      end
      @diagnostics.concat(portability.diagnostics)
      result = JavaScript::Module.new(parsed, compiled, portability, backend: effective_backend(parsed)).source
      ArtifactWriter.write!(@output, result, source_path: @path) if @output
      result
    end

    def legacy_target
      target = @options[:target_ruby]
      return unless target
      raise ArgumentError, "--target-ruby requires static generation; remove --eval" if @eval_mode

      require_relative "source/legacy_ruby"
      Source::LegacyRuby.new(target)
    end

    def validate_legacy_source!(parsed)
      raise ArgumentError, "--target-ruby requires --standalone" unless standalone?(parsed)

      @legacy_ruby.validate_source!(parsed, backend: @options.fetch(:backend, parsed.config[:backend]).to_sym)
    end

    def generate_static(parsed)
      raise ArgumentError, "--profile requires a DFA backend; firstmatch cannot be profiled" if
        @options[:profile] && @options.fetch(:backend, parsed.config[:backend]).to_sym == :firstmatch
      # Profile plans are chosen per lexer state and cannot see the previous token.
      raise ArgumentError, "--profile does not support after_token: or not_after_token: rules" if
        @options[:profile] && token_filters?(parsed)
      validate_reject!(parsed) if reject?(parsed)

      compiled = compile_parsed(parsed)
      @diagnostics = Array(compiled.diagnostics)
      validate_diagnostics!(compiled)
      contexts = parser_contexts(compiled)
      capabilities = Capabilities.derive(parsed, compiled, backend: effective_backend(parsed), parser_contexts: !contexts.nil?)
      profile = generation_profile(parsed, compiled, optimize: contexts.nil?) if @options[:profile]
      payload = generated_payload(parsed, compiled)
      indent = Source::Passthrough.indentation(parsed.source, parsed.first_dsl_offset)
      install = "Flexr::Generated.install_compiled!(self, #{payload})\n"
      if contexts
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support parser-state contexts")' \
          ' unless defined?(Flexr::Runtime::ParserContexts)'
        install = "#{guard}\n#{indent}#{install}#{indent}Flexr::Runtime::ParserContexts.install(self, #{ruby_literal(contexts)})\n"
      end
      shortest_states = parsed.config.dig(:options, :shortest_states)
      if shortest_states
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support shortest-match states")' \
          ' unless defined?(Flexr::Runtime::ShortestMatch)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if parsed.config.dig(:options, :indentation)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime lacks indentation support") unless respond_to?(:indentation)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if parsed.rules.any? { |rule| !rule.priority.to_i.zero? }
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support explicit rule priority")' \
          ' unless Flexr::IR::Rule.method_defined?(:loses_priority_tie?)'
        install = "#{guard}\n#{indent}#{install}"
      end
      token_filters = token_filters?(parsed)
      if token_filters
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support previous-token rule filters")' \
          ' unless defined?(Flexr::Runtime::TokenFilters)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if reject?(parsed)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support reject!")' \
          ' unless defined?(Flexr::Runtime::Reject)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if parsed.rules.any?(&:channel)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support token channels")' \
          ' unless defined?(Flexr::Runtime::Channels)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if compiled.rules.any?(&:capture_patterns)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support named regexp captures")' \
          ' unless defined?(Flexr::Runtime::Captures)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if regexp_end_context?(compiled) || compiled.rules.any? { |rule| rule.capture_patterns&.any?(Array) }
        capability = if regexp_end_context?(compiled)
          "defined?(Flexr::Automaton::EndContext)"
        else
          "Flexr::Automaton::Acceptance.method_defined?(:valid_end?)"
        end
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support next-byte conditions")'
        install = "#{guard} unless #{capability}\n#{indent}#{install}"
      end
      if compiled.rules.any?(&:contextual_patterns)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support ordered regexp context")' \
          ' unless defined?(Flexr::Runtime::ContextualRegexp)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if compiled.rules.any? { |rule| rule.contextual_patterns&.any? { |pattern| pattern&.replay } }
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support ordered streaming regexp selection")'
        guard += ' unless defined?(Flexr::Runtime::ContextualRegexp) && Flexr::Runtime::ContextualRegexp.method_defined?(:replay)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if compiled.rules.any? { |rule| rule.contextual_patterns&.any? { |pattern| pattern&.invalid_eof } }
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support regexp source-end assertions")'
        guard += ' unless defined?(Flexr::Runtime::ContextualRegexp) && Flexr::Runtime::ContextualRegexp.method_defined?(:invalid_eof)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if compiled.rules.any? { |rule| rule.contextual_patterns&.any? { |pattern| pattern&.capture_names } }
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support regexp word boundary captures")'
        guard += ' unless defined?(Flexr::Runtime::ContextualRegexp) && Flexr::Runtime::ContextualRegexp.method_defined?(:capture_names)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if regexp_lookbehind?(compiled)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support regexp lookbehind")' \
          ' unless defined?(Flexr::Runtime::Lookbehind)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if regexp_left_context?(compiled)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support regexp left context")' \
          ' unless defined?(Flexr::Automaton::LeftContext)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if regexp_lookahead?(compiled)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support regexp lookahead")' \
          ' unless defined?(Flexr::Automaton::Lookahead)'
        install = "#{guard}\n#{indent}#{install}"
      end
      if uses_delegation?(parsed)
        guard = 'Flexr::Generated.incompatible_artifact!("runtime does not support lexer delegation")' \
          ' unless defined?(Flexr::Runtime::DelegatedTokens)'
        install = "#{guard}\n#{indent}#{install}"
      end
      stable_direct = profile.nil? && !token_filters && stable_direct?(parsed, compiled, capabilities)
      batch = batch_actions(parsed) if stable_direct && !standalone?(parsed)
      scanner = Codegen::Table.new(compiled).source(
        indent: indent, direct: effective_backend(parsed) == :direct, shortest_states: shortest_states,
        parser_contexts: !contexts.nil?, packed: table_format == :packed, profile: profile,
        token_filters: token_filters, stable_direct: stable_direct, batch_actions: batch
      )
      scanner = @legacy_ruby.lower(scanner) if @legacy_ruby
      install = "#{install}#{scanner}"
      install = "#{install}#{generated_action_source(parsed, indent)}"
      if batch
        install << "#{indent}FLEXR_BATCH_ACTION_SOURCE = instance_method(:__flexr_generated_execute).source_location.map(&:freeze).freeze\n"
        install << "#{indent}private_constant :FLEXR_BATCH_ACTION_SOURCE\n"
      end
      edits = parsed.dsl_edits.dup
      parsed.rules.each do |rule|
        next unless rule.bind_action && !rule.reads_locals && inline_simple_action(rule.action_source)

        edits.map! { |edit| edit.first(2) == rule.span ? [*rule.span, ""] : edit }
      end
      edits.concat(parsed.flexr_require_spans.map { |span| [*span, ""] }) if standalone?(parsed)
      result = Source::Passthrough.rewrite(
        parsed.source, edits, insertion: parsed.first_dsl_offset, payload: install
      )
      digest = Digest::SHA256.hexdigest(result)
      header = [
        "# Generated by flexr. DO NOT EDIT.",
        "# source: #{parsed.path}",
        "# spec-digest: sha256:#{digest}",
        "# artifact-schema: #{Generated::ARTIFACT_SCHEMA_VERSION}",
        "# runtime-abi: #{Generated::RUNTIME_ABI_VERSION}",
        "# unicode: #{Unicode::VERSION}",
        "# backend: #{effective_backend(parsed)}",
        "# compiled: true",
        "# eval: #{@eval_mode}",
        "# standalone: #{standalone?(parsed)}",
        "# capabilities: #{capabilities.names.to_a.join(',')}"
      ]
      header.concat(profile.header_lines) if profile
      prefix = standalone_prefix(parsed, compiled, parser_contexts: !contexts.nil?, profile: profile) if standalone?(parsed)
      Source::Passthrough.insert_after_preamble(result, "#{header.join("\n")}\n#{prefix}")
    end

    def stable_direct?(parsed, compiled, capabilities)
      return false unless effective_backend(parsed) == :direct && compiled.machines.one? && !@legacy_ruby
      return false if effective_options(parsed)[:allow_empty_match]
      machine = compiled.machines.fetch(:initial)
      return false if machine.backup_memo_states || machine.dfa.context_dependent_end?

      capabilities.names.all? { |name| %i[longest opaque_actions priority].include?(name) }
    end

    def batch_actions(parsed)
      return unless %i[array yield].include?(parsed.config.fetch(:token_kind)) && parsed.config.fetch(:eof_rules).empty?

      actions = parsed.rules.map do |rule|
        next [:skip] if rule.action == :skip
        next [:text, rule.action[1]] if rule.action.is_a?(Array) && rule.action.first == :emit
        next unless rule.bind_action && !rule.reads_locals

        body = inline_simple_action(rule.action_source)
        match = BATCH_EMISSION.match(body) if body
        next unless match

        kind, value = BATCH_VALUES.fetch(match[2])
        [kind, match[1].to_sym, value]
      end
      actions if actions.all?
    end

    def generation_profile(parsed, compiled, optimize:)
      require_relative "source/generation_profile"

      Source::GenerationProfile.new(parsed, compiled, backend: effective_backend(parsed), options: effective_options(parsed),
                                    patterns: @options[:profile], output: @output, optimize: optimize)
    end

    def standalone_prefix(parsed, compiled, parser_contexts:, profile: nil)
      source = embedded_runtime(parsed, compiled, parser_contexts: parser_contexts, profile: profile)
      "raise LoadError, \"flexr requires Ruby 3.4 or newer\" if RUBY_VERSION < \"3.4\"\nrequire \"json\"\nrequire \"monitor\"\n#{source}\n"
    end

    def parser_contexts(compiled)
      rows = parser_terminal_rows
      return unless rows

      terminal_sets = []
      indices = {}
      states = rows.map do |terminals|
        set = terminals.uniq.sort.freeze
        indices[set] ||= begin
          terminal_sets << set
          terminal_sets.length - 1
        end
      end
      rule_masks = terminal_sets.map do |terminals|
        compiled.rules.reduce(0) do |mask, rule|
          eligible = rule.skip? || rule.channel || if rule.emits
            rule.emits.intersect?(terminals)
          else
            !rule.emit? || terminals.include?(rule.action[1])
          end
          eligible ? mask | (1 << rule.index) : mask
        end
      end
      {states: states, terminal_sets: terminal_sets, rule_masks: rule_masks}
    end

    def parser_terminal_rows
      if (path = @options[:lrama_grammar])
        require_relative "grammar/lrama"
        Grammar::Lrama.read(path)
      elsif (path = @options[:racc_grammar])
        require_relative "grammar/racc"
        Grammar::Racc.read(path)
      end
    end

    def generated_payload(parsed, compiled)
      definitions = parsed.rules.map do |rule|
        compiled_rule = compiled.rules.fetch(rule.index)
        conditions = Array(rule.pattern_conditions).map do |condition|
          [condition.rule_index, condition.pattern_index, condition.bol_only, condition.end_anchor]
        end
        priority = ("priority: #{rule.priority}, " unless rule.priority.to_i.zero?)
        channel = "channel: #{ruby_literal(rule.channel)}, " if rule.channel
        emits = "emits: #{ruby_literal(rule.emits)}, " if rule.emits
        filters = %i[after_token not_after_token].filter_map do |name|
          "#{name}: #{ruby_literal(rule[name])}, " if rule[name]
        end.join
        capture_patterns = compiled_rule.capture_patterns
        captures = "capture_patterns: #{ruby_literal(capture_patterns)}, " if capture_patterns
        tagged = tagged_capture_expression(compiled_rule.tagged_capture_programs) if
          compiled_rule.respond_to?(:tagged_capture_programs)
        contextual = compiled_rule.contextual_patterns
        context = "contextual_patterns: #{ruby_literal(contextual)}, " if contextual
        "{ index: #{rule.index}, patterns: #{ruby_literal(rule.patterns)}, pattern_conditions: #{ruby_literal(conditions)}, trailing: #{ruby_literal(rule.trailing)}, " \
          "#{trailing_dfa_expression(rule, parsed, compiled_rule.trailing_dfa)}" \
          "#{priority}" \
          "action: #{generated_rule_action(rule)}, states: #{rule.states.inspect}, " \
          "#{channel}#{emits}#{filters}#{captures}#{tagged}#{context}bol_only: #{ruby_literal(rule.bol_only)}, end_anchor: #{ruby_literal(rule.end_anchor)} }"
      end
      "{ artifact: #{ruby_literal(artifact_metadata)}, rules: [#{definitions.join(', ')}], " \
        "backend: #{ruby_literal(effective_backend(parsed))}, " \
        "token_kind: #{ruby_literal(@options.fetch(:token_kind, parsed.config[:token_kind]))}, " \
        "encoding: #{encoding_expression(parsed.config[:encoding])}, " \
        "declared_tokens: #{ruby_literal(parsed.config[:declared_tokens])}, " \
        "options: #{generated_options_expression(parsed)}, " \
        "eof_rules: #{eof_rules_expression(parsed.config[:eof_rules] || {})}, " \
        "states: #{ruby_literal(parsed.states.keys.reject { |name| name == :initial })}, " \
        "inclusive_states: #{ruby_literal(parsed.states.transform_values { |value| value[:inclusive] })}, " \
        "compiled: #{compiled_expression(compiled, compression: table_compression(parsed),
                                         backend: effective_backend(parsed), standalone: standalone?(parsed))} }"
    end

    def tagged_capture_expression(programs)
      return unless programs

      definitions = programs.map do |program|
        next unless program
        next {whole_capture: program.whole_capture, encoding: program.encoding.name} if program.whole_capture

        rows = program.transitions.map do |row|
          row.each_index.chunk { |index| row.fetch(index) }.filter_map do |step, classes|
            [classes.first, classes.last, *step] if step
          end
        end
        {byte_classes: program.byte_classes, rows: rows, acceptances: program.acceptances, groups: program.groups,
         register_count: program.register_count, encoding: program.encoding.name}
      end
      "tagged_capture_program_data: #{ruby_literal(definitions)}, "
    end

    def artifact_metadata
      Generated.artifact_metadata
    end

    def compile_parsed(parsed, construction: Automaton::Compiler::DEFAULT_CONSTRUCTION)
      states = parsed.states.each_with_index.to_h do |(name, value), index|
        [name.to_sym, IR::State.new(name: name.to_sym, inclusive: value[:inclusive], id: index, location: value[:location])]
      end
      rules = parsed.rules.map do |rule|
        IR::Rule.new(index: rule.index, patterns: rule.patterns, trailing: normalize_trailing(rule.trailing),
                     action: rule.action, states: rule.states, bol_only: rule.bol_only,
                     end_anchor: rule.end_anchor, location: rule.span, channel: rule.channel, priority: rule.priority, emits: rule.emits,
                     after_token: rule.after_token, not_after_token: rule.not_after_token)
      rescue CompileError => e
        e.diagnostic.location ||= rule.span if e.diagnostic
        raise
      end
      spec = IR::Spec.new(
        class_name: parsed.class_name, superclass: "Flexr::Lexer",
        backend: @options.fetch(:backend, parsed.config[:backend]),
        token_kind: @options.fetch(:token_kind, parsed.config[:token_kind]),
        encoding: parsed.config[:encoding], options: effective_options(parsed).merge(warn_level: @options[:warn_level]),
        declared_tokens: parsed.config[:declared_tokens], states: states, rules: rules,
        eof_rules: parsed.config[:eof_rules] || {}, verbatim: parsed.source
      )
      compiled = Automaton::Compiler.new(spec, construction: construction).compile
      @resolved_backend = resolve_backend(spec.backend, compiled)
      parsed.rules.each do |rule|
        compiled_rule = spec.rules.fetch(rule.index)
        rule.pattern_conditions = compiled_rule.pattern_conditions
      end
      compiled
    end

    def effective_backend(parsed)
      @resolved_backend || resolve_backend(@options.fetch(:backend, parsed.config[:backend]).to_sym, nil)
    end

    def resolve_backend(requested, compiled)
      return requested unless requested == :auto
      return :table unless compiled

      Automaton::BackendCostModel.choose(compiled)
    end

    def normalize_trailing(value)
      case value
      when nil, ::Regexp, Pattern
        value
      when String
        ::Regexp.new(::Regexp.escape(value))
      else
        diagnostic = Diagnostics.error("FLEXR-E018", "followed_by must be a Regexp, String, or Pattern")
        raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
      end
    end

    def compiled_expression(compiled, compression: :none, backend: :table, standalone: false)
      machines = compiled.machines.map do |name, machine|
        direct = Codegen::Direct.new(compiled).generate(state: name) if backend == :direct
        data = dfa_data(machine.dfa, compression: compression, direct: direct)
        flags = { backup_memo_states: machine.backup_memo_states, backup_recovery_states: machine.backup_recovery_states }
        flags[:push_backup_bytes] = Automaton::Analysis.backup(machine.dfa, witness: false).maximum_bytes || false if
          standalone && backend != :firstmatch
        fields = flags.compact.map { |field, states| ", #{field}: #{ruby_literal(states)}" }.join
        "#{ruby_literal(name)} => { state_name: #{ruby_literal(machine.state_name)}, dfa: #{ruby_literal(data)}#{fields} }"
      end
      # W016 is derived from wall-clock compilation time and must not make
      # generated source (or its golden digest) vary between runs.
      diagnostics = compiled.diagnostics.reject { |diagnostic| diagnostic.code == "FLEXR-W016" }.map(&:to_h)
      "{ machines: { #{machines.join(', ')} }, states: #{ruby_literal(compiled.states)}, " \
        "stats: #{ruby_literal(compiled.stats)}, diagnostics: #{ruby_literal(diagnostics)} }"
    end

    def trailing_dfa_expression(rule, parsed, dfa)
      return "" unless rule.trailing

      dfa ||= Flexr.compile_pattern(normalize_trailing(rule.trailing), encoding: parsed.config[:encoding],
                                   options: effective_options(parsed).slice(:unicode, :max_backreference_expansion))
      "trailing_dfa: #{ruby_literal(dfa_data(dfa, compression: table_compression(parsed)))}, "
    rescue CompileError => e
      e.diagnostic.location ||= rule.span if e.diagnostic
      raise
    end

    def dfa_data(dfa, compression:, direct: nil)
      data = {
        **dfa.acceptance_data, ec: dfa.ec, class_count: dfa.class_count,
        state_count: dfa.states, start: dfa.start, rule_ids: dfa.rule_ids
      }
      data[:starts] = dfa.starts if dfa.starts
      data[:left_context] = dfa.left_context.to_h if dfa.left_context
      pack_tables = %i[rows full].include?(compression) || table_format == :packed
      if direct
        data[:direct] = direct
      elsif pack_tables
        packed = Codegen::TablePacker.pack(dfa.transitions, compression: compression)
        data[:packed] = if table_format == :packed
          Codegen::TablePacker.encode(packed)
        else
          packed
        end
      else
        data[:transitions] = dfa.transitions
      end
      data
    end

    def standalone?(parsed)
      @options.fetch(:standalone, parsed.config[:options]&.key?(:standalone) || false)
    end

    def effective_options(parsed)
      options = (parsed.config[:options] || {}).dup
      %i[accel max_dfa_states table_compression table_format].each do |name|
        options[name] = @options[name] if @options.key?(name)
      end
      options[:standalone] = true if standalone?(parsed)
      options[:reject] = true if parsed.uses_reject
      options
    end

    def generated_options_expression(parsed)
      options = effective_options(parsed)
      options[:reject_states] = parsed.reject_states if parsed.reject_states
      shortest = options.delete(:shortest_states)
      literal = ruby_literal(options)
      return literal unless shortest

      "#{literal}.merge(shortest_states: #{ruby_literal(shortest)}.freeze)"
    end

    def table_compression(parsed)
      @options.fetch(:table_compression, parsed.config[:options]&.fetch(:table_compression, :rows) || :rows).to_sym
    end

    def table_format
      @options.fetch(:table_format, :literal).to_sym
    end

    def embedded_runtime(parsed, compiled, parser_contexts: false, profile: nil)
      sources = RUNTIME_SOURCES + INCREMENTAL_RUNTIME_SOURCES + PARALLEL_RUNTIME_SOURCES + TOKEN_TAPE_RUNTIME_SOURCES
      sources << "automaton/end_context.rb" if regexp_end_context?(compiled) || compiled.rules.any?(&:contextual_patterns)
      sources << "automaton/left_context.rb" if regexp_left_context?(compiled)
      sources << "runtime/lookbehind.rb" if regexp_lookbehind?(compiled)
      sources << "automaton/lookahead.rb" if regexp_lookahead?(compiled) || compiled.rules.any?(&:contextual_patterns)
      sources << "runtime/contextual_regexp.rb" if compiled.rules.any?(&:contextual_patterns)
      sources.insert(sources.index("runtime/checkpoint.rb"), "runtime/backup_memo.rb") if
        compiled.machines.values.any? { |machine| machine.backup_memo_states || machine.backup_recovery_states }
      sources << "runtime/input_stack.rb" if parsed.uses_input_stack || parsed.config.dig(:options, :input_stack)
      sources << "runtime/indentation.rb" if parsed.config.dig(:options, :indentation)
      sources << "runtime/delimiters.rb" if parsed.uses_dynamic_delimiters || parsed.config.dig(:options, :dynamic_delimiters)
      if effective_backend(parsed) == :firstmatch
        sources.insert(sources.index("runtime/interpreter.rb"), "runtime/firstmatch.rb")
      else
        sources.concat(DFA_ERROR_RUNTIME_SOURCES)
        sources.push("automaton/whole_token.rb", "runtime/whole_token.rb") if
          effective_options(parsed)[:accel] == :strscan || profile&.whole_tokens&.any?
      end
      sources.insert(6, *MATCHER_RUNTIME_SOURCES) if matcher_runtime?(parsed)
      sources.insert(6, "pattern.rb") if parsed.uses_patterns ||
        parsed.rules.any? { |rule| rule.trailing.is_a?(Pattern) || rule.patterns.any?(Pattern) }
      sources << "runtime/channels.rb" if parsed.uses_rule_sets || parsed.rules.any?(&:channel) || uses_delegation?(parsed)
      sources << "runtime/captures.rb" if compiled.rules.any?(&:capture_patterns)
      sources << "runtime/token_filters.rb" if token_filters?(parsed)
      sources.push("runtime/reject_limit_error.rb", "runtime/reject.rb") if reject?(parsed)
      sources.push("automaton/tagged_dfa.rb", "runtime/tagged_captures.rb", "generated/tagged_capture_programs.rb") if
        compiled.rules.any? { |rule| rule.respond_to?(:tagged_capture_programs) && rule.tagged_capture_programs }
      sources << "runtime/tagged_trailing.rb" if effective_backend(parsed) != :firstmatch && compiled.rules.any?(&:trailing)
      sources << "runtime/parser_contexts.rb" if parser_contexts
      sources.push("dsl/shortest_states.rb", "runtime/shortest_match.rb") if parsed.config.dig(:options, :shortest_states)
      sources << "runtime/delegation.rb" if uses_delegation?(parsed)
      sources << "rules.rb" if parsed.uses_rule_sets
      return read_runtime_sources(sources) unless @legacy_ruby

      helpers = %w[source/legacy_ruby_record.rb]
      helpers << "source/legacy_ruby_fiber.rb" if @legacy_ruby.version == "2.5"
      helpers << "source/legacy_ruby_match.rb" if compiled.rules.any? { |rule| rule.capture_patterns || rule.contextual_patterns }
      sources -= INCREMENTAL_RUNTIME_SOURCES + PARALLEL_RUNTIME_SOURCES
      @legacy_ruby.lower(read_runtime_sources(helpers + sources))
    end

    def read_runtime_sources(sources)
      sources.map do |relative|
        File.binread(File.expand_path(relative, __dir__)).gsub(/\r\n?/, "\n")
      end.join("\n")
    end

    def regexp_end_context?(compiled)
      compiled.machines.values.any? { |machine| machine.dfa.context_dependent_end? } ||
        compiled.rules.any? { |rule| rule.trailing_dfa&.context_dependent_end? }
    end

    def regexp_left_context?(compiled)
      compiled.machines.values.any? { |machine| machine.dfa.starts } ||
        compiled.rules.any? do |rule|
          rule.trailing_dfa&.starts || rule.contextual_patterns&.any? { |pattern| pattern&.left_context }
        end
    end

    def regexp_lookbehind?(compiled)
      !Runtime::Lookbehind.graphs(compiled).empty?
    end

    def regexp_lookahead?(compiled)
      compiled.machines.values.any? { |machine| machine.dfa.lookahead? } ||
        compiled.rules.any? { |rule| rule.trailing_dfa&.lookahead? }
    end

    def matcher_runtime?(parsed)
      effective_backend(parsed) == :firstmatch || parsed.rules.any?(&:trailing)
    end

    def reject?(parsed)
      parsed.uses_reject || parsed.config.dig(:options, :reject) == true
    end

    def validate_reject!(parsed)
      return unless effective_backend(parsed) == :firstmatch

      diagnostic = Diagnostics.error(
        "FLEXR-E013", "reject! requires a longest-match backend",
        help: "use backend :table, :direct, or :auto; firstmatch has no ranked candidates to retry"
      )
      raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
    end

    def token_filters?(parsed)
      parsed.rules.any? { |rule| rule.after_token || rule.not_after_token }
    end

    def uses_delegation?(parsed)
      parsed.uses_delegation || parsed.config.dig(:options, :delegation)
    end

    def encoding_expression(encoding)
      encoding == Encoding::BINARY ? "Encoding::BINARY" : "Encoding::UTF_8"
    end

    def eof_rules_expression(rules)
      pairs = rules.map { |state, action| "#{ruby_literal(state)} => #{action_expression(action)}" }
      "{ #{pairs.join(', ')} }"
    end

    def action_expression(action)
      return action if action.is_a?(String) && action.start_with?("proc")
      return ruby_literal(action) unless action.is_a?(Proc)

      "proc { emit(nil, text) }"
    end

    def generated_rule_action(rule)
      return ruby_literal(:__flexr_generated_method) if rule.action.is_a?(String) &&
        ((!rule.bind_action && !inline_action_body(rule).nil?) || (!rule.reads_locals && inline_simple_action(rule.action_source)))

      action_expression(rule.action)
    end

    def generated_action_source(parsed, indent)
      lines = ["#{indent}def __flexr_generated_execute(rule)", "#{indent}  case rule.index"]
      keyword_tables = parsed.config.dig(:options, :keyword_tables)
      parsed.rules.each do |rule|
        lines << "#{indent}  when #{rule.index}"
        body = inline_simple_action(rule.action_source) if rule.bind_action && !rule.reads_locals
        if rule.bind_action && body.nil?
          lines << "#{indent}    instance_exec(&self.class.__flexr_generated_actions.fetch(rule.index))"
          next
        end
        body ||= inline_action_body(rule, keyword_tables: keyword_tables)
        if body.nil?
          lines << "#{indent}    instance_exec(&rule.action)"
        else
          body.lines.each { |line| lines << "#{indent}    #{line.rstrip}" }
        end
      end
      lines << "#{indent}  else"
      lines << "#{indent}    instance_exec(&rule.action)"
      lines << "#{indent}  end"
      lines << "#{indent}end\n"
      lines.join("\n")
    end

    def inline_action_body(rule, keyword_tables: nil)
      action = rule.action
      case action
      when :skip
        ""
      when Array
        return unless action.first == :emit

        type = action.fetch(1)
        return keyword_action_body(type) if !rule.channel && keyword_tables&.key?(type)

        "emit(#{ruby_literal(type)}, text)"
      when String
        return inline_simple_action(rule.action_source) if rule.action_source
        return unless action.start_with?("proc")

        body = action.delete_prefix("proc").strip
        if body.start_with?("{") && body.end_with?("}")
          body = body[1...-1]
          return nil if body.lstrip.start_with?("|")
          return body.strip
        end
        return nil unless body.start_with?("do") && body.end_with?("end")

        body.delete_prefix("do")[0...-3].strip
      end
    end

    def keyword_action_body(type)
      literal = ruby_literal(type)
      <<~RUBY
        value = text
        lexeme = @text_start == @match_start ? value : @buffer.byteslice(@match_start...@match_end)
        lexeme = lexeme.dup.force_encoding(::Encoding::UTF_8) unless lexeme.encoding == ::Encoding::UTF_8
        entry = self.class.__flexr_config.options.fetch(:keyword_tables).fetch(#{literal})[lexeme]
        emit(entry ? entry.first : #{literal}, value)
      RUBY
    end

    # Hash#inspect changed from hash rockets to keyword-style labels in Ruby
    # 4. Generated source and its golden digests must be identical on every
    # supported Ruby, so serialize the small set of Ruby literals used in the
    # generated payload ourselves.
    def ruby_literal(value)
      case value
      when Hash
        return "{}" if value.empty?

        entries = value.map do |key, nested|
          if key.is_a?(Symbol) && key.to_s.match?(/\A[a-zA-Z_]\w*\z/)
            "#{key}: #{ruby_literal(nested)}"
          else
            "#{ruby_literal(key)} => #{ruby_literal(nested)}"
          end
        end
        "{#{entries.join(', ')}}"
      when Array
        "[#{value.map { |item| ruby_literal(item) }.join(', ')}]"
      when Automaton::Acceptance
        "::Flexr::Automaton::Acceptance.new(**#{ruby_literal(value.to_h)})"
      when Automaton::LeftContext::Graph
        "::Flexr::Automaton::LeftContext::Graph.new(**#{ruby_literal(value.to_h)})"
      when Automaton::Lookahead
        "::Flexr::Automaton::Lookahead.new(**#{ruby_literal(value.to_h)})"
      when Automaton::DFA
        "::Flexr::Generated.load_dfa(#{ruby_literal(dfa_data(value, compression: :rows))})"
      when Runtime::ContextualRegexp
        definition = value.to_h
        definition.delete(:invalid_eof) unless value.invalid_eof
        definition.delete(:left_context) unless value.left_context
        definition.delete(:replay) unless value.replay
        %i[history_bytes invalid_left invalid_both capture_names].each { |key| definition.delete(key) unless definition[key] }
        "::Flexr::Runtime::ContextualRegexp.new(**#{ruby_literal(definition)})"
      when Pattern
        "::Flexr::Pattern.__flexr_restore(#{value.operation.inspect}, #{ruby_literal(value.operands)}, #{ruby_literal(value.name)})"
      else
        value.inspect
      end
    end

    def inline_simple_action(source)
      body = source.to_s.strip
      return if body.include?('#{') || body.match?(/text\.byteslice\([^)]*[A-Za-z_]/)
      body = body[1...-1].strip if body.start_with?("{") && body.end_with?("}")
      match = INLINE_EMIT.match(body)
      return unless match

      arguments = match[1].to_s.strip
      return unless arguments.empty? || INLINE_EMIT_ARGUMENTS.match?(arguments)

      arguments.empty? ? "emit" : "emit #{arguments}"
    end

    def validate_diagnostics!(compiled)
      return unless @options[:warn_as_error]

      diagnostic = Array(compiled.diagnostics).find do |item|
        item.warning? && (@options.fetch(:warn_level, :default) == :all || item.code != "FLEXR-W016")
      end
      return unless diagnostic

      raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
    end

    def generate_from_runtime(source)
      loader = Object.new
      loader.define_singleton_method(:load_spec) do
        # --eval is opt-in and intentionally executes trusted specification code.
        eval(source, TOPLEVEL_BINDING, @path, 1) # rubocop:disable Security/Eval
      end
      loader.instance_variable_set(:@path, @path)
      loader.load_spec
      passthrough = Source::PrismReader.new(source, path: @path).read(allow_dynamic: true)
      classes = ObjectSpace.each_object(Class).select { |klass| klass.respond_to?(:__flexr_spec) }
      classes.select! do |klass|
        name = klass.name.to_s
        (passthrough.class_name.nil? || name == passthrough.class_name || name.end_with?("::#{passthrough.class_name}")) &&
          klass != Flexr::Lexer && klass.__flexr_rules.any?
      end
      klass = classes.last
      raise CompileError, "--eval could not find a Flexr::Lexer class" unless klass

      # --eval is intentionally explicit; the generated file still contains
      # executable action source, but its metadata is deterministic for this run.
      parsed = klass.__flexr_spec
      if (indentation = parsed.options[:indentation])
        (passthrough.config[:options] ||= {})[:indentation] = indentation
      end
      if (shortest = parsed.options[:shortest_states])
        (passthrough.config[:options] ||= {})[:shortest_states] = shortest
      end
      if (limit = parsed.options[:max_backreference_expansion])
        (passthrough.config[:options] ||= {})[:max_backreference_expansion] = limit
      end
      if (tables = parsed.options[:keyword_tables])
        (passthrough.config[:options] ||= {})[:keyword_tables] = tables
        passthrough.config[:declared_tokens] |= parsed.declared_tokens
      end
      runtime_rules = parsed.rules.to_h { |rule| [rule.index, rule] }
      passthrough.rules.each do |rule|
        runtime_rule = runtime_rules.fetch(rule.index)
        rule.patterns = runtime_rule.patterns
        rule.trailing = runtime_rule.trailing
        rule.emits = runtime_rule.emits
        rule.priority = runtime_rule.priority
        rule.after_token = runtime_rule.after_token
        rule.not_after_token = runtime_rule.not_after_token
        next unless rule.dynamic_channel || rule.channel || runtime_rule.channel

        rule.channel = runtime_rule.channel
        next unless runtime_rule.skip? || runtime_rule.emit?

        rule.action = runtime_rule.action
        next unless rule.bind_action

        rule.bind_action = false
        passthrough.dsl_edits.map! { |edit| edit.first(2) == rule.span ? [*rule.span, ""] : edit }
      end
      generate_static(passthrough)
    end
  end
end
