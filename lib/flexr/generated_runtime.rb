# frozen_string_literal: true

raise LoadError, "flexr 2.0 requires Ruby 3.4 or newer" if RUBY_VERSION < "3.4"

require_relative "runtime/kernel"

module Flexr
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
  autoload :Options, File.expand_path("options", __dir__)
  autoload :Pattern, File.expand_path("pattern", __dir__)
  autoload :TokenTape, File.expand_path("token_tape", __dir__)
  autoload :RakeTask, File.expand_path("rake_task", __dir__)
  autoload :Recognizer, File.expand_path("runtime/interpreted", __dir__)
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
    autoload :Minimizer, File.expand_path("automaton/minimizer", __dir__)
    autoload :NFA, File.expand_path("automaton/nfa", __dir__)
    autoload :NFABuilder, File.expand_path("automaton/nfa", __dir__)
    autoload :NFAState, File.expand_path("automaton/nfa", __dir__)
    autoload :NFATransition, File.expand_path("automaton/nfa", __dir__)
    autoload :ReferenceDFA, File.expand_path("automaton/reference_dfa", __dir__)
    autoload :TaggedDFA, File.expand_path("automaton/tagged_dfa", __dir__)
    autoload :WholeToken, File.expand_path("automaton/acceleration", __dir__)
  end

  module Regexp
    autoload :AST, File.expand_path("regexp/ast", __dir__)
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

  module Runtime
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
    autoload :Location, File.expand_path("runtime/location", __dir__)
    autoload :Parallel, File.expand_path("runtime/parallel", __dir__)
    autoload :ParallelPlan, File.expand_path("runtime/parallel_plan", __dir__)
    autoload :ParserContexts, File.expand_path("runtime/parser_contexts", __dir__)
    autoload :Push, File.expand_path("runtime/push", __dir__)
    autoload :Record, File.expand_path("runtime/record", __dir__)
    autoload :RejectLimitError, File.expand_path("runtime/reject_limit_error", __dir__)
    autoload :RelexScanner, File.expand_path("runtime/relex_scanner", __dir__)
    autoload :PositionedIncremental, File.expand_path("runtime/positioned_incremental", __dir__)
    autoload :RelexSequence, File.expand_path("runtime/relex_sequence", __dir__)
    autoload :ShortestMatch, File.expand_path("runtime/interpreted", __dir__)
    autoload :StringScannerSupport, File.expand_path("runtime/string_scanner_support", __dir__)
    autoload :TaggedCaptures, File.expand_path("runtime/tagged_captures", __dir__)
    autoload :TaggedTrailing, File.expand_path("runtime/interpreted", __dir__)
    autoload :Token, File.expand_path("runtime/token", __dir__)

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
