# frozen_string_literal: true

require "digest"
require_relative "runtime" unless defined?(Flexr::Lexer)
require_relative "artifact_writer"
require_relative "capabilities"
require_relative "codegen"
require_relative "source"

module Flexr
  class Generator
    attr_reader :portability

    def diagnostics
      @rule_file ? @rule_file.original_diagnostics(@diagnostics) : @diagnostics
    end

    INLINE_EMIT = /\Aemit(?:\s+(.+?))?\z/
    INLINE_EMIT_ARGUMENTS = /\A(?::[A-Za-z_]\w*|true|false|nil|-?\d+(?:\.\d+)?|"(?:\\.|[^"])*"|'(?:\\.|[^'])*'|text(?:\.(?:to_f|to_i|bytesize|byteslice\([^()\n]+\)))?|lineno|line)(?:\s*,\s*(?::[A-Za-z_]\w*|true|false|nil|-?\d+(?:\.\d+)?|"(?:\\.|[^"])*"|'(?:\\.|[^'])*'|text(?:\.(?:to_f|to_i|bytesize|byteslice\([^()\n]+\)))?|lineno|line))*\z/

    BATCH_EMISSION = /\Aemit :([A-Za-z_]\w*)(?:,\s*(text|true|false|nil|text\.upcase|text\.to_f|text\.to_i|text\.byteslice\(1\.\.\.-1\)))?\z/
    BATCH_VALUES = {
      nil => [:text], "text" => [:text], "true" => [:literal, true], "false" => [:literal, false], "nil" => [:literal, nil],
      "text.upcase" => [:upcase], "text.to_f" => [:float], "text.to_i" => [:integer], "text.byteslice(1...-1)" => [:interior]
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
    # Embedded runtime files whose scanner methods come from Runtime::ScanKernel.
    SCANNER_SOURCES = {
      "runtime/interpreter.rb" => :interpreter, "runtime/recognizer.rb" => :recognizer,
      "runtime/backup_memo.rb" => :backup, "runtime/tagged_trailing.rb" => :tagged_trailing,
      "runtime/last_acceptance.rb" => :last_acceptance,
      "runtime/shortest_match.rb" => :shortest, "runtime/firstmatch.rb" => :firstmatch
    }.freeze

    MATCHER_RUNTIME_SOURCES = %w[
      regexp/ast.rb regexp/parser.rb regexp/unsupported.rb
      unicode/utf8_splitter.rb unicode/data/properties.rb unicode/data/case_folding.rb
      unicode/property.rb unicode/reference_regexp.rb unicode/case_fold.rb regexp/matcher.rb automaton/reference_dfa.rb
    ].freeze

    STABLE_SCAN_CAPABILITIES = %i[
      captures channels delegation delimiters end_anchors eof_actions indentation input_stack keywords longest lookahead
      lookbehind more_less opaque_actions priority reject shortest_states start_anchors tagged_captures token_filters
      trailing_context word_boundary
    ].freeze
    private_constant :STABLE_SCAN_CAPABILITIES

    RULE_COLUMNS = %i[
      index patterns pattern_conditions trailing trailing_dfa priority action states channel emits capture_patterns
      tagged_capture_program_data contextual_patterns bol_only end_anchor after_token not_after_token
    ].freeze
    REQUIRED_RULE_COLUMNS = %i[index patterns pattern_conditions trailing action states bol_only end_anchor].freeze
    private_constant :RULE_COLUMNS, :REQUIRED_RULE_COLUMNS

    # Output files that are missing or out of date. Only +check: true+ fills it, and writes nothing.
    attr_reader :stale_outputs

    def initialize(path, output: nil, eval_mode: false, options: {}, check: false)
      @check = check
      @stale_outputs = []
      @path = path
      @output = output
      @eval_mode = eval_mode
      @options = options
      @diagnostics = []
    end

    def generate
      @rule_file = nil
      raise ArgumentError, "expected a rule file (.flexr, .l, .lex), got #{@path}" unless Source.rule_file?(@path)
      raise ArgumentError, "rule files are static; remove --eval" if @eval_mode
      validate_ruby_regexp_options! if @options[:ruby_regexp]
      validate_recognizer_options! if @options[:recognizer]
      return generate_javascript if @options[:target].to_s == "js"
      raise ArgumentError, "--dts requires --target js" if @options[:dts]
      raise ArgumentError, "choose one parser grammar: --lrama-grammar or --racc-grammar" if
        @options[:lrama_grammar] && @options[:racc_grammar]

      ArtifactWriter.ensure_distinct!(@path, @output) if @output
      grammar = @options[:lrama_grammar] || @options[:racc_grammar]
      ArtifactWriter.ensure_distinct!(grammar, @output) if @output && grammar
      ensure_distinct_signature!(:rbs, grammar)
      @legacy_ruby = legacy_target
      parsed = read_spec
      validate_legacy_source!(parsed) if @legacy_ruby
      result = if @options[:ruby_regexp]
        require_relative "codegen/ruby_regexp"
        Codegen::RubyRegexp.new(parsed).source
      else
        generate_static(parsed)
      end
      result = @legacy_ruby.artifact(result, path: @path) if @legacy_ruby
      write(@output, result) if @output
      write_signature(parsed) if @options[:rbs]
      result
    rescue CompileError => e
      raise unless @rule_file

      raise @rule_file.original_error(e)
    end

    private

    def write(path, content)
      return ArtifactWriter.write!(path, content, source_path: @path) unless @check

      @stale_outputs << path unless ArtifactWriter.current?(path, content)
    end

    def read_spec
      parsed = Source.read(@path)
      @rule_file = parsed.rule_file
      parsed
    end

    def ensure_distinct_signature!(option, grammar = nil)
      return unless (signature = @options[option])

      [@path, grammar].compact.each { |input| ArtifactWriter.ensure_distinct!(input, signature) }
      raise ArgumentError, "--#{option} and the generated lexer must use different paths" if
        @output && File.expand_path(signature) == File.expand_path(@output)
    end

    def write_signature(parsed)
      require_relative "source/signature"
      write(@options[:rbs], Source::Signature.render(parsed))
    end

    JAVASCRIPT_INCOMPATIBLE_OPTIONS = %i[standalone isolate_runtime target_ruby profile lrama_grammar racc_grammar rbs].freeze
    private_constant :JAVASCRIPT_INCOMPATIBLE_OPTIONS

    def generate_javascript
      JAVASCRIPT_INCOMPATIBLE_OPTIONS.each do |name|
        raise ArgumentError, "--target js cannot be combined with --#{name.to_s.tr('_', '-')}" if @options[name]
      end

      require_relative "javascript"
      ArtifactWriter.ensure_distinct!(@path, @output) if @output
      ensure_distinct_signature!(:dts)
      parsed = read_spec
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
      mod = JavaScript::Module.new(parsed, compiled, portability, backend: effective_backend(parsed))
      result = mod.source
      write(@output, result) if @output
      write(@options[:dts], mod.declarations) if @options[:dts]
      result
    end

    def validate_ruby_regexp_options!
      raise ArgumentError, "--ruby-regexp requires a rule file (.l, .lex, or .flexr) and --standalone" unless
        Source.rule_file?(@path) && @options[:standalone]

      compatible = %i[ruby_regexp standalone isolate_runtime target_ruby color]
      compatible << :warn_as_error unless @options[:warn_as_error]
      incompatible = @options.keys - compatible
      return if incompatible.empty?

      flag = incompatible.first == :warn_level ? "warn" : incompatible.first.to_s.tr("_", "-")
      raise ArgumentError, "--ruby-regexp cannot be combined with --#{flag}"
    end

    def validate_recognizer_options!
      %i[target target_ruby isolate_runtime profile lrama_grammar racc_grammar rbs token_kind accel table_format table_compression].each do |name|
        raise ArgumentError, "--recognizer cannot be combined with --#{name.to_s.tr('_', '-')}" if @options[name]
      end
    end

    def legacy_target
      target = @options[:target_ruby]
      return unless target

      require_relative "source/legacy_ruby"
      Source::LegacyRuby.new(target)
    end

    def validate_legacy_source!(parsed)
      raise ArgumentError, "--target-ruby requires --standalone" unless standalone?(parsed)

      @legacy_ruby.validate_source!(parsed, backend: @options.fetch(:backend, parsed.config[:backend]).to_sym)
    end

    def generate_static(parsed)
      if @options[:isolate_runtime]
        raise ArgumentError, "--isolate-runtime requires --standalone" unless standalone?(parsed)
        raise ArgumentError, "--rbs cannot describe an isolated runtime" if @options[:rbs]
      end
      raise ArgumentError, "--profile requires a DFA backend; firstmatch cannot be profiled" if
        @options[:profile] && @options.fetch(:backend, parsed.config[:backend]).to_sym == :firstmatch
      # Profile plans are chosen per lexer state and cannot see the previous token.
      raise ArgumentError, "--profile does not support after_token: or not_after_token: rules" if
        @options[:profile] && token_filters?(parsed)
      validate_reject!(parsed) if reject?(parsed)

      compiled = compile_parsed(parsed)
      @diagnostics = Array(compiled.diagnostics)
      validate_diagnostics!(compiled)
      if @options[:recognizer]
        require_relative "codegen/recognizer"
        return Codegen::Recognizer.new(compiled).source(parsed, backend: effective_backend(parsed))
      end
      contexts = parser_contexts(compiled)
      capabilities = Capabilities.derive(parsed, compiled, backend: effective_backend(parsed), parser_contexts: !contexts.nil?)
      profile = generation_profile(parsed, compiled, optimize: contexts.nil?) if @options[:profile]
      machines = ordered_machines(parsed, compiled) if @ordered && contexts.nil?
      compiled.machines = machines if machines
      @ordered_tables = !machines.nil?
      payload = generated_payload(parsed, compiled, capabilities)
      indent = Source::Passthrough.indentation(parsed.source, parsed.first_dsl_offset)
      # The payload lists the lexer's capabilities; the runtime names any it lacks with FLEXR-E020.
      install = "Flexr::Generated.install_compiled!(self, #{payload})\n"
      install = "#{install}#{indent}Flexr::Runtime::ParserContexts.install(self, #{ruby_literal(contexts)})\n" if contexts
      shortest_states = parsed.config.dig(:options, :shortest_states)
      token_filters = token_filters?(parsed)
      stable_scan = profile.nil? && stable_scan?(parsed, compiled, capabilities)
      batch = batch_actions(parsed) if stable_scan && !shortest_states&.any? && !(token_filters && parsed.config.dig(:options, :indentation))
      deferred_acceleration = parsed.declarative_require_span && !standalone?(parsed) && profile.nil? && contexts.nil? &&
        %i[table direct].include?(effective_backend(parsed)) && lightweight_actions?(parsed)
      scanner = Codegen::Table.new(compiled).source(
        indent: indent, direct: effective_backend(parsed) == :direct, shortest_states: shortest_states,
        parser_contexts: !contexts.nil?, profile: profile,
        token_filters: token_filters, stable_scan: stable_scan, batch_actions: batch,
        struct_tokens: effective_token_kind(parsed) == :struct,
        deferred_acceleration: deferred_acceleration, ordered: @ordered_tables,
        multiple_folds: @ordered_tables && @ordered.rules.any? { |rule| rule.contextual_patterns&.any? { |plan| plan&.replay == :folding } },
        binary: parsed.config[:encoding] == Encoding::BINARY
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
      if deferred_acceleration
        loader = <<~RUBY.chomp
          begin
            require "flexr/generated_runtime"
          rescue LoadError => error
            raise unless error.path == "flexr/generated_runtime"

            require "flexr" unless defined?(Flexr::Generated)
          end
        RUBY
        edits << [*parsed.declarative_require_span, loader]
      end
      result = Source::Passthrough.rewrite(
        parsed.source, edits, insertion: parsed.first_dsl_offset, payload: install
      )
      digest = Digest::SHA256.hexdigest(result)
      metadata = [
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
      metadata.concat(profile.metadata_lines) if profile
      code_end = result.bytesize - parsed.data_bytesize
      separator = result.getbyte(code_end - 1) == 10 ? "\n" : "\n\n"
      result.bytesplice(code_end, 0, "#{separator}#{metadata.join("\n")}\n")
      prefix = standalone_prefix(parsed, compiled, parser_contexts: !contexts.nil?, profile: profile, batch: !batch.nil?) if standalone?(parsed)
      if @options[:isolate_runtime]
        require_relative "source/isolated_runtime"
        result = Source::IsolatedRuntime.render(result, prefix, parsed)
        prefix = nil
      end
      notice = Source.generated_notice(parsed.path)
      notice << "\n" << prefix if prefix
      Source::Passthrough.insert_after_preamble(result, notice)
    end

    # The states of a firstmatch lexer with tables that select in rule order, so that it scans like a table lexer.
    # Scans with expect: skip rules, which these tables cannot do, and still try the rules in order.
    def ordered_machines(parsed, compiled)
      return if @legacy_ruby || effective_options(parsed)[:allow_empty_match]

      require_relative "automaton/ordered_dfa"
      dfas = compiled.machines.transform_values do |machine|
        Automaton::OrderedDFA.build(@ordered.rules.select { |rule| machine.dfa.rule_ids.include?(rule.index) })
      end
      return unless dfas.each_value.all?

      compiled.machines.to_h do |name, machine|
        dfa = dfas.fetch(name)
        # A class of the new tables can join bytes that the longest-match tables tell apart.
        bytes = (0..255).group_by { |byte| dfa.ec[byte] }
        first_rules = Array.new(dfa.class_count) do |class_id|
          bytes.fetch(class_id).flat_map { |byte| machine.first_rules.fetch(machine.dfa.ec[byte]) }.uniq.sort.freeze
        end
        memo_states, = Automaton::Analysis.backup_memo_states(dfa)
        [name, Automaton::Machine.new(**machine.to_h, dfa: dfa, first_rules: first_rules.freeze, backup_memo_states: memo_states)]
      end
    end

    def stable_scan?(parsed, compiled, capabilities)
      return false if @legacy_ruby || !(@ordered_tables || %i[direct table].include?(effective_backend(parsed)))
      return false if effective_options(parsed)[:allow_empty_match]
      shortest = effective_options(parsed)[:shortest_states]&.any?
      return false if (token_filters?(parsed) || shortest) && parsed.rules.any?(&:trailing)
      return false if compiled.machines.each_value.any? { |machine| machine.dfa.accepts.values_at(*(machine.dfa.starts || machine.dfa.start)).any?(&:any?) }

      (capabilities.names - [:firstmatch]).all? { |name| STABLE_SCAN_CAPABILITIES.include?(name) }
    end

    def batch_actions(parsed)
      return unless %i[array yield struct].include?(effective_token_kind(parsed))

      keyword_tables = parsed.config.dig(:options, :keyword_tables)
      actions = parsed.rules.map do |rule|
        next [:skip] if rule.action == :skip
        next [:keyword, rule.action[1]] if rule.action.is_a?(Array) && !rule.channel && keyword_tables&.key?(rule.action[1])
        next [:text, rule.action[1]] if rule.action.is_a?(Array) && rule.action.first == :emit
        next [:fallback] unless rule.bind_action && !rule.reads_locals

        body = inline_simple_action(rule.action_source)
        match = BATCH_EMISSION.match(body) if body
        next batch_steps(parsed, rule) || [:fallback] unless match

        kind, value = BATCH_VALUES.fetch(match[2])
        [kind, match[1].to_sym, value]
      end
      # Batches return only the default channel. Struct tokens there carry the tokens of other channels as trivia.
      struct = effective_token_kind(parsed) == :struct
      actions = actions.zip(parsed.rules).map do |action, rule|
        next action if rule.channel.nil? || %i[fallback skip].include?(action.first)

        struct ? [*action.values_at(0..3), rule.channel] : [:skip]
      end
      actions if actions.any? { |kind,| kind != :fallback }
    end

    # An action that skips the text or emits a value read from it, and changes the state at most once.
    def batch_steps(parsed, rule)
      steps = Source::ActionEffects.value_steps(rule)
      return unless steps

      emissions, changes = steps.partition { |name,| %i[emit skip].include?(name) }
      _, state = changes.first
      return if changes.any? && (changes.size > 1 || rule.channel || reject?(parsed) || !(state.nil? || parsed.states.key?(state)))

      name, type, value = emissions.last
      kind = value ? :expression : :text
      [name == :emit ? kind : :skip, type, value, changes.first]
    end

    def generation_profile(parsed, compiled, optimize:)
      require_relative "source/generation_profile"

      Source::GenerationProfile.new(parsed, compiled, backend: effective_backend(parsed), options: effective_options(parsed),
                                    patterns: @options[:profile], output: @output, optimize: optimize)
    end

    def standalone_prefix(parsed, compiled, parser_contexts:, profile: nil, batch: false)
      source = embedded_runtime(parsed, compiled, parser_contexts: parser_contexts, profile: profile, batch: batch)
      <<~RUBY
        raise LoadError, "flexr requires Ruby 3.4 or newer" if RUBY_VERSION < "3.4"
        require "json"
        require "monitor"
        begin
          require "strscan"
        rescue LoadError
        end
        #{source}
      RUBY
    end

    def lightweight_actions?(parsed)
      return false if reject?(parsed)

      parsed.rules.all? do |rule|
        next false if rule.after_token || rule.not_after_token

        rule.action_source.nil? || inline_simple_action(rule.action_source)
      end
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

    # Schema 3 stores one Ruby literal column per rule field. Optional columns are
    # omitted when no rule uses them.
    def generated_payload(parsed, compiled, capabilities)
      contextual = shared_literals(compiled.rules.map(&:contextual_patterns))
      rows = parsed.rules.map do |rule|
        compiled_rule = compiled.rules.fetch(rule.index)
        conditions = Array(rule.pattern_conditions).map do |condition|
          [condition.rule_index, condition.pattern_index, condition.bol_only, condition.end_anchor]
        end
        tagged = tagged_capture_expression(compiled_rule.tagged_capture_programs)
        {
          index: rule.index.to_s, patterns: ruby_literal(rule.patterns), pattern_conditions: ruby_literal(conditions),
          trailing: ruby_literal(rule.trailing), trailing_dfa: trailing_dfa_expression(rule, parsed, compiled_rule.trailing_dfa),
          priority: (rule.priority.to_s unless rule.priority.to_i.zero?), action: generated_rule_action(rule),
          states: rule.states.inspect, channel: (ruby_literal(rule.channel) if rule.channel),
          emits: (ruby_literal(rule.emits) if rule.emits),
          after_token: (ruby_literal(rule.after_token) if rule.after_token),
          not_after_token: (ruby_literal(rule.not_after_token) if rule.not_after_token),
          capture_patterns: (ruby_literal(compiled_rule.capture_patterns) if compiled_rule.capture_patterns),
          tagged_capture_program_data: tagged,
          contextual_patterns: contextual.fetch(rule.index),
          bol_only: ruby_literal(rule.bol_only), end_anchor: ruby_literal(rule.end_anchor)
        }
      end
      columns = RULE_COLUMNS.filter_map do |name|
        values = rows.map { |row| row[name] }
        next unless REQUIRED_RULE_COLUMNS.include?(name) || values.any?

        "#{name}: [#{values.map { |value| value || 'nil' }.join(', ')}]"
      end
      "{ artifact: #{ruby_literal(artifact_metadata(capabilities.names.to_a))}, rules: { #{columns.join(', ')} }, " \
        "backend: #{ruby_literal(effective_backend(parsed))}, " \
        "token_kind: #{ruby_literal(effective_token_kind(parsed))}, " \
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
      ruby_literal(definitions)
    end

    def artifact_metadata(capabilities)
      Generated.artifact_metadata(capabilities)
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
        token_kind: effective_token_kind(parsed),
        encoding: parsed.config[:encoding], options: effective_options(parsed).merge(warn_level: @options[:warn_level]),
        declared_tokens: parsed.config[:declared_tokens], states: states, rules: rules,
        eof_rules: parsed.config[:eof_rules] || {}, verbatim: parsed.source
      )
      # Only the ordered programs, which the artifact leaves out, tell which firstmatch rules can win.
      ordered = spec.dup.tap { |copy| copy.rules = rules.map(&:dup) } if spec.backend == :firstmatch
      compiled = Automaton::Compiler.new(spec, construction: construction).compile
      @ordered = Automaton::Compiler.new(ordered, retain_firstmatch_order: true).compile if ordered
      compiled.diagnostics = @ordered.diagnostics if ordered
      @resolved_backend = resolve_backend(spec.backend, compiled)
      parsed.rules.each do |rule|
        compiled_rule = spec.rules.fetch(rule.index)
        rule.pattern_conditions = compiled_rule.pattern_conditions
      end
      compiled.diagnostics = Array(compiled.diagnostics) + Source::ActionEffects.action_diagnostics(parsed) +
                             (parsed.rule_file&.then { |file| file.body_diagnostics + file.variable_diagnostics + file.comment_diagnostics } || [])
      compiled
    end

    def effective_token_kind(parsed)
      @options.fetch(:token_kind, parsed.config[:token_kind])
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
        flags = { backup_memo_states: machine.backup_memo_states, backup_recovery_states: machine.backup_recovery_states,
                  first_rules: machine.first_rules }
        flags[:push_backup_bytes] = Automaton::Analysis.backup(machine.dfa, witness: false).maximum_bytes || false if
          standalone && backend != :firstmatch
        fields = flags.compact.map { |field, states| ", #{field}: #{ruby_literal(states)}" }.join
        "#{ruby_literal(name)} => { state_name: #{ruby_literal(machine.state_name)}, dfa: #{ruby_literal(data)}#{fields} }"
      end
      # W016 is derived from wall-clock compilation time and must not make
      # generated source (or its golden digest) vary between runs.
      diagnostics = self.diagnostics.reject { |diagnostic| diagnostic.code == "FLEXR-W016" }.map(&:to_h)
      "{ machines: { #{machines.join(', ')} }, states: #{ruby_literal(compiled.states)}, " \
        "stats: #{ruby_literal(compiled.stats)}, diagnostics: #{ruby_literal(diagnostics)} }"
    end

    def trailing_dfa_expression(rule, parsed, dfa)
      return unless rule.trailing

      dfa ||= Flexr.compile_pattern(normalize_trailing(rule.trailing), encoding: parsed.config[:encoding],
                                   options: effective_options(parsed).slice(:unicode, :max_backreference_expansion))
      ruby_literal(dfa_data(dfa, compression: table_compression(parsed)))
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
        # The direct backend keeps one flattened table; packing only changes its encoding.
        data[:direct] = table_format == :packed ? Codegen::TablePacker.encode_direct(direct) : direct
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
      @options.fetch(:table_format, :packed).to_sym
    end

    def embedded_runtime(parsed, compiled, parser_contexts: false, profile: nil, batch: false)
      sources = embedded_runtime_sources(parsed, compiled, parser_contexts, profile)
      if batch
        core = sources.index("runtime/core.rb")
        sources = [*sources.take(core), "runtime/batch_hooks.rb", "runtime/core.rb", "runtime/token_batch.rb", *sources.drop(core + 1)]
      end
      scanners = embedded_scanners(parsed, sources)
      return "#{read_runtime_sources(sources)}\n#{scanners}" unless @legacy_ruby

      helpers = %w[source/legacy_ruby_record.rb]
      helpers << "source/legacy_ruby_fiber.rb" if @legacy_ruby.version == "2.5"
      helpers << "source/legacy_ruby_match.rb" if compiled.rules.any? { |rule| rule.capture_patterns || rule.contextual_patterns }
      sources -= INCREMENTAL_RUNTIME_SOURCES + PARALLEL_RUNTIME_SOURCES
      @legacy_ruby.lower("#{read_runtime_sources(helpers + sources)}\n#{scanners}")
    end

    def embedded_runtime_sources(parsed, compiled, parser_contexts, profile)
      sources = RUNTIME_SOURCES + INCREMENTAL_RUNTIME_SOURCES + PARALLEL_RUNTIME_SOURCES + TOKEN_TAPE_RUNTIME_SOURCES
      sources.concat(regexp_context_sources(compiled))
      sources.insert(sources.index("runtime/checkpoint.rb"), "runtime/backup_memo.rb") if
        compiled.machines.values.any? { |machine| machine.backup_memo_states || machine.backup_recovery_states }
      sources.concat(input_runtime_sources(parsed))
      if effective_backend(parsed) == :firstmatch
        sources.insert(sources.index("runtime/interpreter.rb"), "runtime/firstmatch.rb")
      else
        sources.concat(DFA_ERROR_RUNTIME_SOURCES)
        sources.push("automaton/whole_token.rb", "runtime/whole_token.rb") if
          effective_options(parsed)[:accel] == :strscan || profile&.whole_tokens&.any?
      end
      after_ir = sources.index("ir.rb") + 1
      if matcher_runtime?(parsed)
        sources.insert(after_ir, *MATCHER_RUNTIME_SOURCES)
        sources.insert(sources.index("unicode/data/properties.rb") + 1, "unicode/data/extended_properties.rb") if
          extended_unicode_properties?(parsed)
      end
      sources.insert(after_ir, "pattern.rb") if parsed.rules.any? { |rule| rule.trailing.is_a?(Pattern) || rule.patterns.any?(Pattern) }
      sources.concat(feature_runtime_sources(parsed, compiled, parser_contexts))
      extensions = %w[automaton/lookahead.rb runtime/lookbehind.rb generated/tagged_capture_programs.rb]
      index = sources.index { |path| extensions.include?(path) }
      sources.insert(index, "generated/regexp_extensions.rb") if index
      sources
    end

    def regexp_context_sources(compiled)
      contextual = compiled.rules.any?(&:contextual_patterns)
      sources = []
      sources << "automaton/end_context.rb" if regexp_end_context?(compiled) || contextual
      sources << "automaton/left_context.rb" if regexp_left_context?(compiled)
      sources << "runtime/lookbehind.rb" if regexp_lookbehind?(compiled)
      sources << "automaton/lookahead.rb" if regexp_lookahead?(compiled) || contextual
      sources << "runtime/contextual_regexp.rb" if contextual
      sources
    end

    def conditional_ends?(compiled)
      compiled.rules.any?(&:trailing) || compiled.machines.each_value.any? do |machine|
        machine.dfa.starts || Runtime::ScanKernel.conditional_ends?(machine.dfa)
      end
    end

    def input_runtime_sources(parsed)
      sources = []
      sources << "runtime/input_stack.rb" if parsed.uses_input_stack || parsed.config.dig(:options, :input_stack)
      sources << "runtime/indentation.rb" if parsed.config.dig(:options, :indentation)
      sources << "runtime/delimiters.rb" if parsed.uses_dynamic_delimiters || parsed.config.dig(:options, :dynamic_delimiters)
      sources
    end

    def feature_runtime_sources(parsed, compiled, parser_contexts)
      sources = []
      sources << "runtime/channels.rb" if parsed.rules.any?(&:channel) || uses_delegation?(parsed)
      sources << "runtime/captures.rb" if compiled.rules.any?(&:capture_patterns)
      sources << "runtime/token_filters.rb" if token_filters?(parsed)
      sources.push("runtime/reject_limit_error.rb", "runtime/reject.rb") if reject?(parsed)
      sources.push("automaton/tagged_dfa.rb", "runtime/tagged_captures.rb", "generated/tagged_capture_programs.rb") if
        compiled.rules.any?(&:tagged_capture_programs)
      sources << "runtime/tagged_trailing.rb" if effective_backend(parsed) != :firstmatch && compiled.rules.any?(&:trailing)
      sources << "runtime/last_acceptance.rb" if effective_backend(parsed) != :firstmatch && conditional_ends?(compiled)
      sources << "runtime/parser_contexts.rb" if parser_contexts
      sources.push("dsl/shortest_states.rb", "runtime/shortest_match.rb") if parsed.config.dig(:options, :shortest_states)
      sources << "runtime/delegation.rb" if uses_delegation?(parsed)
      sources
    end

    # Standalone lexers embed the kernel's scanner methods for each embedded
    # owner instead of the kernel. Loaded artifacts use eager tables, so the
    # fixed-source scanner needs only the backend's table layout.
    def embedded_scanners(parsed, sources)
      layout = effective_backend(parsed) == :direct ? :direct : :rows
      targets = SCANNER_SOURCES.filter_map { |path, target| target if sources.include?(path) }
      Runtime::ScanKernel.standalone_source(targets, layouts: [layout])
    end

    def read_runtime_sources(sources)
      sources.map do |relative|
        File.binread(File.expand_path(relative, __dir__)).gsub(/\r\n?/, "\n").delete_prefix("# frozen_string_literal: true\n\n")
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
      Runtime::Lookbehind.needed?(compiled)
    end

    def regexp_lookahead?(compiled)
      compiled.machines.values.any? { |machine| machine.dfa.lookahead? } ||
        compiled.rules.any? { |rule| rule.trailing_dfa&.lookahead? }
    end

    def matcher_runtime?(parsed)
      effective_backend(parsed) == :firstmatch || parsed.rules.any?(&:trailing)
    end

    def extended_unicode_properties?(parsed)
      parsed.rules.flat_map { |rule| rule.patterns + [rule.trailing] }.grep(::Regexp).any? do |regexp|
        regexp.source.scan(/\\[pP]\{\^?([^}]*)\}/).any? do |(name)|
          canonical = Unicode::Property.canonical_name(name)
          !canonical.start_with?("POSIX_") && !Unicode::Data::PROPERTIES.key?(canonical)
        end
      end
    end

    def reject?(parsed)
      parsed.uses_reject || parsed.config.dig(:options, :reject) == true
    end

    def validate_reject!(parsed)
      return unless effective_backend(parsed) == :firstmatch

      diagnostic = Diagnostics.error(
        "FLEXR-E013", "reject! requires a longest-match backend", location: parsed.rules.find(&:rejects)&.span,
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

    # Literals for values that share objects such as the tables of \b, which take about 200 KB each.
    # The first use of a shared object assigns it to a local variable, and the others read the variable.
    def shared_literals(values)
      @literal_uses = Hash.new(0).compare_by_identity
      values.each { |value| ruby_literal(value) }
      @literal_names = {}.compare_by_identity
      values.map { |value| ruby_literal(value) if value }
    ensure
      @literal_uses = @literal_names = nil
    end

    def shared_literal(object)
      return yield unless @literal_uses
      return (@literal_uses[object] += 1) == 1 ? yield : "" unless @literal_names
      return yield if @literal_uses.fetch(object) == 1

      @literal_names[object] || begin
        literal = yield
        "(#{@literal_names[object] = "_shared#{@literal_names.length}"} = #{literal})"
      end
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
        shared_literal(value) { "::Flexr::Automaton::Acceptance.new(**#{ruby_literal(value.to_h)})" }
      when Automaton::LeftContext::Graph
        shared_literal(value) { "::Flexr::Automaton::LeftContext::Graph.new(**#{ruby_literal(value.to_h)})" }
      when Automaton::Lookahead
        shared_literal(value) { "::Flexr::Automaton::Lookahead.new(**#{ruby_literal(value.to_h)})" }
      when Automaton::DFA
        shared_literal(value) { "::Flexr::Generated.load_dfa(#{ruby_literal(dfa_data(value, compression: :rows))})" }
      when Runtime::ContextualRegexp
        definition = value.to_h
        definition.delete(:invalid_eof) unless value.invalid_eof
        definition.delete(:left_context) unless value.left_context
        definition.delete(:replay) unless value.replay
        %i[history_bytes invalid_left invalid_both capture_names].each { |key| definition.delete(key) unless definition[key] }
        "::Flexr::Runtime::ContextualRegexp.new(**#{ruby_literal(definition)})"
      when ::Regexp
        return value.inspect unless value.source.match?(/#[{$@]/)

        # A literal would interpolate this text when the generated file loads.
        "::Regexp.new(#{value.source.dump}#{'.b' if value.source.encoding == Encoding::BINARY}, #{value.options})"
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
      body = body[2...-3].strip if body.start_with?("do") && body.end_with?("end")
      body = "emit #{body[5...-1].strip}" if body.start_with?("emit(") && body.end_with?(")")
      return body if BATCH_EMISSION.match?(body)

      match = INLINE_EMIT.match(body)
      return unless match

      arguments = match[1].to_s.strip
      return unless arguments.empty? || INLINE_EMIT_ARGUMENTS.match?(arguments)

      arguments.empty? ? "emit" : "emit #{arguments}"
    end

    def validate_diagnostics!(compiled)
      return unless @options[:warn_as_error]

      diagnostics = Array(compiled.diagnostics)
      diagnostics = @rule_file.rule_diagnostics(diagnostics) if @rule_file
      diagnostic = diagnostics.find do |item|
        item.warning? && (@options.fetch(:warn_level, :default) == :all || item.code != "FLEXR-W016")
      end
      return unless diagnostic

      raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
    end
  end
end
