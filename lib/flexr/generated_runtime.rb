# frozen_string_literal: true

raise LoadError, "flexr requires Ruby 3.4 or newer" if RUBY_VERSION < "3.4"

require_relative "runtime/kernel"

module Flexr
  errors = File.expand_path("errors", __dir__)
  %i[Error CompileError LexError UnsupportedRegexpError StaticResolutionError FrozenSpecificationError].each { |name| autoload name, errors }
  autoload :ActionResolver, File.expand_path("action_resolver", __dir__)
  autoload :ArtifactWriter, File.expand_path("artifact_writer", __dir__)
  autoload :CLI, File.expand_path("cli", __dir__)
  autoload :Codegen, File.expand_path("codegen", __dir__)
  autoload :Diagnostic, File.expand_path("diagnostics", __dir__)
  autoload :Diagnostics, File.expand_path("diagnostics", __dir__)
  autoload :DiagnosticSet, File.expand_path("diagnostics", __dir__)
  autoload :Export, File.expand_path("export", __dir__)
  autoload :Generator, File.expand_path("generator", __dir__)
  autoload :Importer, File.expand_path("importer", __dir__)
  autoload :Keywords, File.expand_path("keywords", __dir__)
  autoload :Options, File.expand_path("options", __dir__)
  autoload :Pattern, File.expand_path("pattern", __dir__)
  autoload :TokenTape, File.expand_path("token_tape", __dir__)
  autoload :RakeTask, File.expand_path("rake_task", __dir__)
  autoload :Recognizer, File.expand_path("runtime/interpreted", __dir__)
  autoload :RejectAfterEffectError, File.expand_path("runtime/reject_limit_error", __dir__)
  autoload :Source, File.expand_path("source", __dir__)
  autoload :Trace, File.expand_path("trace", __dir__)

  module Automaton
    autoload :Accel, File.expand_path("automaton/acceleration", __dir__)
    autoload :Analysis, File.expand_path("automaton/analysis", __dir__)
    autoload :BackendCostModel, File.expand_path("automaton/backend_cost_model", __dir__)
    autoload :ByteClassSet, File.expand_path("automaton/byte_class_set", __dir__)
    autoload :Compiler, File.expand_path("automaton/compiler", __dir__)
    autoload :ContextualRegexpCompiler, File.expand_path("automaton/contextual_regexp_compiler", __dir__)
    autoload :DFAOperations, File.expand_path("automaton/dfa_operations", __dir__)
    autoload :KeywordTables, File.expand_path("automaton/keyword_tables", __dir__)
    autoload :LeftContext, File.expand_path("automaton/left_context", __dir__)
    autoload :Lookahead, File.expand_path("automaton/lookahead", __dir__)
    autoload :Minimizer, File.expand_path("automaton/minimizer", __dir__)
    autoload :NFA, File.expand_path("automaton/nfa", __dir__)
    autoload :NFABuilder, File.expand_path("automaton/nfa", __dir__)
    autoload :NFAState, File.expand_path("automaton/nfa", __dir__)
    autoload :NFATransition, File.expand_path("automaton/nfa", __dir__)
    autoload :ReferenceDFA, File.expand_path("automaton/reference_dfa", __dir__)
    autoload :TaggedDFA, File.expand_path("automaton/tagged_dfa", __dir__)
    autoload :UTF8, File.expand_path("automaton/utf8", __dir__)
    autoload :WholeToken, File.expand_path("automaton/acceleration", __dir__)
  end

  module Regexp
    autoload :AST, File.expand_path("regexp/ast", __dir__)
    autoload :AtomicGroups, File.expand_path("regexp/atomic_groups", __dir__)
    autoload :CharClass, File.expand_path("regexp/char_class", __dir__)
    autoload :Matcher, File.expand_path("regexp/matcher", __dir__)
    autoload :Normalizer, File.expand_path("regexp/normalizer", __dir__)
    autoload :Parser, File.expand_path("regexp/parser", __dir__)
    autoload :Unsupported, File.expand_path("regexp/unsupported", __dir__)
  end

  module Unicode
    autoload :CaseFold, File.expand_path("unicode/case_fold", __dir__)
    autoload :Data, File.expand_path("unicode/data", __dir__)
    autoload :Property, File.expand_path("unicode/property", __dir__)
    autoload :PropertyAutomata, File.expand_path("unicode/property_automata", __dir__)
    autoload :ReferenceRegexp, File.expand_path("unicode/reference_regexp", __dir__)
    autoload :Utf8Splitter, File.expand_path("unicode/utf8_splitter", __dir__)
  end

  module Generated
    autoload :TaggedCapturePrograms, File.expand_path("generated/tagged_capture_programs", __dir__)
  end

  module DSL
    module DeferredOptions
      def keywords(words, among:)
        require_relative "keywords"
        super
      end

      def indentation(newline:, indent:, dedent:, brackets: [], tab_width: 8)
        require_relative "runtime/checkpoint"
        require_relative "runtime/indentation"
        super
      end
    end
    prepend DeferredOptions
    private_constant :DeferredOptions
  end

  class Lexer
    def self.__flexr_compile_runtime!
      require_relative "runtime/lazy_compilation" unless __flexr_runtime_compiled
      super
    end

    def self.rule(...)
      require_relative "runtime"
      super
    end

    def self.on_eof(&)
      require_relative "runtime"
      super
    end

    def self.use(rule_set)
      require_relative "runtime"
      super
    end

    def self.option(*values, **options)
      require_relative "runtime" if !values.all?(Symbol) || values.include?(:reject)
      super
    end

    def self.__flexr_add_generated_rule(definition)
      require_relative "runtime" if definition.key?(:after_token) || definition.key?(:not_after_token)
      super
    end
  end

  module Runtime
    autoload :ActionMethods, File.expand_path("runtime/action_methods", __dir__)
    autoload :TokenFilters, File.expand_path("runtime/token_filters", __dir__)
    autoload :Reject, File.expand_path("runtime/reject", __dir__)
    autoload :ScanKernel, File.expand_path("runtime/scan_kernel", __dir__)
    input_buffer = File.expand_path("runtime/input_buffer", __dir__)
    if const_defined?(:Buffer, false)
      require input_buffer
    else
      autoload :Buffer, input_buffer
    end
    backup_file = File.expand_path("runtime/backup_memo", __dir__)
    autoload :BackupMemo, backup_file
    autoload :BackupScanning, backup_file
    autoload :DelegatedTokens, File.expand_path("runtime/delegation", __dir__)
    autoload :Indentation, File.expand_path("runtime/indentation", __dir__)
    checkpoint_file = File.expand_path("runtime/checkpoint", __dir__)
    autoload :Checkpoint, checkpoint_file
    autoload :CHECKPOINT_FIELDS, checkpoint_file
    private_constant :CHECKPOINT_FIELDS
    # Resolve optional operations through normal Ruby super dispatch, including consumer overrides.
    module DeferredOperations
      def reject!
        require_relative "runtime/reject"
        super
      end

      def on_error=(handler)
        BackupScanning.instance_method(:on_error=).bind_call(self, handler)
      end

      def checkpoint
        require_relative "runtime/checkpoint"
        super
      end

      def restore(checkpoint)
        require_relative "runtime/checkpoint"
        super
      end

      def seek(position)
        require_relative "runtime/checkpoint"
        super
      end

      def delegate(lexer_class, capture:)
        require_relative "runtime/delegation"
        super
      end

      def scan_until(delimiter)
        require_relative "runtime/delimiters"
        super
      end

      def scan_until_line(delimiter)
        require_relative "runtime/delimiters"
        super
      end

      def push_input(input, filename: nil)
        require_relative "runtime/input_stack"
        super
      end
    end
    prepend DeferredOperations
    private_constant :DeferredOperations

    autoload :Boundary, File.expand_path("runtime/boundary", __dir__)
    autoload :Captures, File.expand_path("runtime/captures", __dir__)
    autoload :Channels, File.expand_path("runtime/channels", __dir__)
    autoload :ChannelToken, File.expand_path("runtime/channels", __dir__)
    autoload :ContextualRegexp, File.expand_path("runtime/contextual_regexp", __dir__)
    autoload :Edit, File.expand_path("runtime/incremental", __dir__)
    autoload :ErrorContinuation, File.expand_path("runtime/error_continuation", __dir__)
    autoload :Firstmatch, File.expand_path("runtime/interpreted", __dir__)
    autoload :Incremental, File.expand_path("runtime/incremental", __dir__)
    autoload :Interpreter, File.expand_path("runtime/interpreted", __dir__)
    autoload :LazyCompilation, File.expand_path("runtime/lazy_compilation", __dir__)
    autoload :Location, File.expand_path("runtime/location", __dir__)
    autoload :Lookbehind, File.expand_path("runtime/lookbehind", __dir__)
    autoload :Parallel, File.expand_path("runtime/parallel", __dir__)
    autoload :ParallelPlan, File.expand_path("runtime/parallel_plan", __dir__)
    autoload :ParserContexts, File.expand_path("runtime/parser_contexts", __dir__)
    autoload :Push, File.expand_path("runtime/push", __dir__)
    autoload :Record, File.expand_path("runtime/record", __dir__)
    autoload :RejectError, File.expand_path("runtime/reject_limit_error", __dir__)
    autoload :RejectLimitError, File.expand_path("runtime/reject_limit_error", __dir__)
    autoload :RelexScanner, File.expand_path("runtime/relex_scanner", __dir__)
    autoload :PositionedIncremental, File.expand_path("runtime/positioned_incremental", __dir__)
    autoload :RelexSequence, File.expand_path("runtime/relex_sequence", __dir__)
    autoload :ShortestMatch, File.expand_path("runtime/interpreted", __dir__)
    autoload :StringScannerSupport, File.expand_path("runtime/string_scanner_support", __dir__)
    autoload :TaggedCaptures, File.expand_path("runtime/tagged_captures", __dir__)
    autoload :TaggedTrailing, File.expand_path("runtime/interpreted", __dir__)
    autoload :Token, File.expand_path("runtime/token", __dir__)
    autoload :VERIFIED_OFFLOAD, File.expand_path("runtime/whole_token", __dir__)

    errors = File.expand_path("runtime/errors", __dir__)
    %i[TokenTooLargeError ResourceLimitError NonProgressError BufferTooLargeError StepLimitError LookaheadTooLargeError
       StateStackOverflowError CancelledError InvalidRecoveryActionError].each { |name| autoload name, errors }

    private_constant :ErrorContinuation
  end

  class << self
    attr_reader :cache_dir

    def cache_dir=(directory)
      if directory.nil?
        @cache_dir = nil
      else
        require_relative "automaton/dfa_cache"
        @cache_dir = File.expand_path(directory).freeze
      end
    end

    def compile_pattern(pattern, options: {}, encoding: nil)
      unless pattern.is_a?(::Regexp) || pattern.is_a?(Pattern)
        source = pattern.to_s
        pattern = begin
          ::Regexp.new(source)
        rescue ::RegexpError
          Pattern.build(regexp: source)
        end
      end
      encoding ||= pattern.is_a?(::Regexp) && pattern.encoding == Encoding::BINARY ? Encoding::BINARY : Encoding::UTF_8
      rule = IR::Rule.new(index: 0, patterns: [pattern], action: :skip, states: [:initial])
      state = IR::State.new(name: :initial, inclusive: true, id: 0)
      spec = IR::Spec.new(
        class_name: "Pattern", backend: :table, token_kind: :array,
        encoding: encoding, options: options, declared_tokens: [],
        states: { initial: state }, rules: [rule], eof_rules: {}, verbatim: nil
      )
      Automaton::Compiler.new(spec).compile.machines.fetch(:initial).dfa
    end

    def reference_pattern?(regexp, unicode: false)
      return true if regexp.source.match?(/\\[pP]\{/) || regexp.source.match?(/\[:(?:\^)?[a-z]+:\]/)

      unicode && regexp.encoding != Encoding::BINARY && regexp.source.match?(/\\[dDwWsS]/)
    end

    def parse_pattern(pattern, options: {})
      regexp = pattern.is_a?(::Regexp) ? pattern : ::Regexp.new(pattern.to_s)
      encoding = regexp.encoding == Encoding::BINARY ? Encoding::BINARY : Encoding::UTF_8
      ast = Regexp::Parser.new(regexp.source, options: regexp.options, encoding: encoding,
                               unicode: options[:unicode] == true,
                               max_backreference_expansion: options[:max_backreference_expansion]).parse
      Regexp::Normalizer.new(ast, encoding: encoding, options: regexp.options).normalize
    end
  end
end

require_relative "generated/runtime_capabilities" if Flexr::Generated::ARTIFACT_SCHEMA_VERSION == 3
