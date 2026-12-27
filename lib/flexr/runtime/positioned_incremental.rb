# frozen_string_literal: true

module Flexr
  module Runtime
    class PositionedIncremental < Incremental
      class Scanner < RelexScanner
        def initialize(...)
          super
          @lexer.instance_variable_set(:@token_kind, :struct)
        end
      end
      private_constant :Scanner

      attr_reader :reused_tokens

      # The first LexError at or after a token, as a scan of the whole input raises it if no error comes before that token.
      def lex_error_from(index)
        scanner = RelexScanner.new(@lexer_class, @input, **@options, error_mode: :raise, track_reads: false)
        following = @entries&.bsearch_index { |entry| entry.token_index > index } || @entries&.size
        scanner.restore(@entries[following - 1].boundary) if following&.positive?
        nil while scanner.next_token
      rescue LexError => e
        e
      end

      private

      def scan_all
        @reused_tokens = nil
        lexer = @lexer_class.new(@input, **@options)
        lexer.instance_variable_set(:@token_kind, :struct)
        lexer.tokens.map { |token| copy_token(token) || token }
      end

      def scan(previous, edit)
        @reused_tokens = [0, 0]
        tokens = RelexSequence.new(:move_token)
        entries = RelexSequence.new(:move_entry)
        scanner = Scanner.new(@lexer_class, @input, **@options)
        result = super(previous, edit, scanner, [tokens, entries])
        @reused_tokens.freeze
        result
      end

      def restart(previous, edit, scanner)
        tokens, entries = super
        @reused_tokens[0] = tokens.size
        return [tokens, entries] unless entries.empty?

        [RelexSequence.new(:move_token), RelexSequence.new(:move_entry)]
      end

      def splice_suffix(previous, index, to, tokens, entries)
        from = previous.entries.fetch(index)
        source = from.boundary
        target = to.boundary
        delta = target.position - source.position
        line_delta = target.line - source.line
        column_delta = target.column - source.column
        columns = column_delta.zero? ? {} : { source.line => column_delta }
        offset = RelexSequence::Offset.new(delta, line_delta, columns.freeze,
                                           to.token_index - from.token_index, to.read_end)
        suffix = previous.tokens.drop(from.token_index)
        @reused_tokens[1] = suffix.size
        remaining = previous.entries.drop(index + 1)
        tokens.concat(delta.zero? && line_delta.zero? && column_delta.zero? ? suffix : suffix.shifted(offset))
        entries.concat(to == from ? remaining : remaining.shifted(offset))
      end
    end
  end
end
