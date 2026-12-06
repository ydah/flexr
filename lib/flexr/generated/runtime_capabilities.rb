# frozen_string_literal: true

module Flexr
  module Generated
    # Checks the capabilities that a schema 3 artifact records. Standalone
    # lexers do not embed this file because the generator builds their runtime
    # for the artifact.
    module RuntimeCapabilities
      NAMES = %i[
        longest firstmatch shortest_states priority trailing_context start_anchors end_anchors lookahead lookbehind
        word_boundary captures tagged_captures keywords channels indentation delegation input_stack delimiters
        eof_actions parser_contexts opaque_actions more_less token_filters reject
      ].freeze
      # Probes for capabilities whose runtime code can be absent or replaced.
      # They use defined? and Module#autoload? so that checking an artifact
      # does not load a module that the runtime would load on first use.
      PROBES = {
        firstmatch: -> { defined?(Runtime::Firstmatch) },
        shortest_states: -> { defined?(Runtime::ShortestMatch) },
        priority: -> { IR::Rule.method_defined?(:loses_priority_tie?) },
        start_anchors: -> { defined?(Automaton::LeftContext) },
        end_anchors: lambda do
          defined?(Automaton::EndContext) && (!defined?(Runtime::ContextualRegexp) || Runtime.autoload?(:ContextualRegexp) ||
            Runtime::ContextualRegexp.method_defined?(:invalid_eof))
        end,
        lookahead: -> { defined?(Automaton::Lookahead) },
        lookbehind: -> { defined?(Runtime::Lookbehind) },
        captures: -> { defined?(Runtime::Captures) },
        tagged_captures: -> { defined?(Runtime::TaggedCaptures) },
        channels: -> { defined?(Runtime::Channels) },
        indentation: -> { defined?(Runtime::Indentation) },
        delegation: -> { defined?(Runtime::DelegatedTokens) },
        parser_contexts: -> { defined?(Runtime::ParserContexts) },
        token_filters: -> { defined?(Runtime::TokenFilters) },
        reject: -> { defined?(Runtime::Reject) }
      }.freeze

      module_function

      # Returns the recorded capabilities that this runtime cannot provide, in
      # their recorded order. Only the recorded capabilities are probed.
      def missing(capabilities)
        capabilities.reject { |name| NAMES.include?(name) && (!PROBES.key?(name) || PROBES.fetch(name).call) }
      end

      module Validation
        def validate_artifact!(artifact)
          super
          capabilities = artifact[:capabilities]
          return incompatible_artifact!("capabilities=#{capabilities.inspect}") unless
            capabilities.is_a?(Array) && capabilities.all?(Symbol)

          missing = RuntimeCapabilities.missing(capabilities)
          return if missing.empty?

          names = missing.join(", ")
          diagnostic = Diagnostics.error(
            "FLEXR-E020", "generated artifact needs unavailable runtime capabilities: #{names}",
            help: "load the lexer with a flexr runtime that provides them, or regenerate it with the installed flexr version",
            note: "missing capabilities: #{names}"
          )
          raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
        end
      end
    end

    singleton_class.prepend(RuntimeCapabilities::Validation)
  end
end
