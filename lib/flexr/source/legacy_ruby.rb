# frozen_string_literal: true

module Flexr
  module Source
    class LegacyRuby
      TARGETS = %w[2.5 3.0].freeze
      FORWARDED = "*__flexr_args, **__flexr_keywords, &__flexr_block"
      PROPERTY_ESCAPE = /(?:\A|[^\\])(?:\\\\)*\\[pP]\{/

      attr_reader :version

      def initialize(version)
        raise ArgumentError, "unsupported Ruby target #{version.inspect}; choose 2.5 or 3.0" unless TARGETS.include?(version)

        @version = version
        Source.require_syntrix!("--target-ruby #{version}")
      end

      def validate_source!(parsed, backend:)
        if backend == :firstmatch
          span = parsed.rule_file.directive_locations[:backend] || [parsed.first_dsl_offset, parsed.first_dsl_offset]
          raise_error!("the firstmatch backend requires a modern runtime", span)
        end

        parsed.rules.each do |rule|
          next unless (rule.patterns + [rule.trailing]).any? { |pattern| unicode_property?(pattern) }

          raise_error!("Unicode property escapes require a modern regexp engine", rule.span)
        end
        validate_syntax!(parsed.source, path: parsed.path)
        validate_calls!(parsed)
      end

      def validate_syntax!(source, path:, generated: false)
        result = ::Syntrix.check(source, ruby: version, path: path || "(lexer)")
        return if result.valid?

        diagnostic = result.diagnostics.find { |item| item.severity == :error }
        range = diagnostic&.range
        location = [range.begin, range.end] if range && !generated
        description = generated ? "generated code uses unsupported syntax" : "source uses unsupported syntax"
        raise_error!(description, location, note: diagnostic&.message)
      end

      def artifact(source, path:)
        guard = /^raise LoadError, "flexr requires Ruby (\d+\.\d+) or newer" if RUBY_VERSION < "\1"$/
        raise_error!("generated standalone version guard is missing", nil) unless guard.match?(source)

        lowered = source.sub(guard, "# target-ruby: #{version}\nraise LoadError, \"flexr requires Ruby #{version} or newer\" if RUBY_VERSION < \"#{version}\"")
        validate_syntax!(lowered, path: path, generated: true)
        lowered
      end

      def lower(source)
        RuntimeRewriter.new(source, version).rewrite.force_encoding(source.encoding)
      end

      private

      def unicode_property?(pattern)
        case pattern
        when ::Regexp then PROPERTY_ESCAPE.match?(pattern.source)
        when Pattern
          return PROPERTY_ESCAPE.match?(pattern.operands.first) if pattern.operation == :regexp

          pattern.operands.any? { |operand| unicode_property?(operand) }
        end
      end

      def validate_calls!(parsed)
        tokens = Source.parse_ruby(parsed.source).tokens
        receivers = [nil, "self", parsed.class_name, parsed.class_name.split("::").last]
        tokens.each_with_index do |token, index|
          previous = tokens[index - 1]
          next if %w[tSYMBEG keyword_def].include?(previous.symbol)

          case token.symbol
          when "tCONSTANT"
            next unless token.location.slice == "Ractor"
          when "tIDENTIFIER", "tFID"
            case token.location.slice
            when "incremental", "parallel_tokens"
              next unless receivers.include?(receiver_name(tokens, index))
              next if tokens[index + 1].symbol == "'='"
            when "shareable!"
              next unless %w[Flexr::Generated Generated].include?(receiver_name(tokens, index))
            else
              next
            end
          when "tSTRING_CONTENT"
            next unless previous.symbol == "tREGEXP_BEG" && PROPERTY_ESCAPE.match?(token.location.slice)

            reject_token!("Unicode property escapes require a modern regexp engine", token)
          else
            next
          end
          reject_token!("#{token.location.slice} requires a modern runtime", token)
        end
      end

      def receiver_name(tokens, index)
        return unless ["'.'", "tANDDOT", "tCOLON2"].include?(tokens[index - 1].symbol)

        index -= 2
        names = [tokens[index].location.slice]
        while index >= 2 && tokens[index - 1].symbol == "tCOLON2"
          index -= 2
          names.unshift(tokens[index].location.slice)
        end
        names.join("::")
      end

      def reject_token!(message, token)
        raise_error!(message, [token.location.start_offset, token.location.end_offset])
      end

      # Only Flexr's own embedded runtime and generated scan loop pass through
      # this rewriter. Syntrix locates code tokens so strings and comments stay
      # intact. The templates use one-line endless methods and aligned end lines.
      class RuntimeRewriter
        FORWARDING = {
          "tAMPER" => "&__flexr_block", "tSTAR" => "*__flexr_args", "tDSTAR" => "**__flexr_keywords", "tBDOT3" => FORWARDED
        }.freeze
        BLOCK_SUFFIXES = { "filter_map" => ".select(&:itself)", "to_h" => ".to_h" }.freeze
        REMOVED = /\Gdef (?:self\.)?(?:incremental|parallel_tokens|shareable!)(?!\w)/
        ENDLESS = /\Gdef [^\s(]+(?:\([^\n)]*\))?[ \t]+(=)[ \t]+.*$/

        def initialize(source, version)
          @source = source.b
          @tokens = Source.parse_ruby(source).tokens
          @version = version
          @edits = []
          @skip_until = 0
        end

        def rewrite
          @tokens.each_with_index do |token, index|
            start = token.location.start_offset
            next if start < @skip_until

            finish = token.location.end_offset
            case token.symbol
            when "keyword_def"
              rewrite_method(start)
            when "tAMPER", "tSTAR", "tDSTAR", "tBDOT3"
              @edits << [start, finish, FORWARDING.fetch(token.symbol)] if ["','", "')'"].include?(@tokens[index + 1].symbol)
            when "tDOT2"
              @edits << [finish, finish, "-1"] if @version == "2.5" && ["']'", "')'"].include?(@tokens[index + 1].symbol)
            when "tCONSTANT", "tIDENTIFIER"
              rewrite_call(token.location.slice, start, finish, @tokens[index - 1].symbol)
            end
          end
          output = @source.dup
          @edits.sort_by(&:first).reverse_each { |first, last, text| output[first...last] = text.b }
          output
        end

        private

        def indentation(start)
          first = start.zero? ? 0 : (@source.rindex("\n", start - 1) || -1) + 1
          @source.byteslice(first...start)[/\A[ \t]*/]
        end

        def rewrite_method(start)
          if REMOVED.match?(@source, start)
            indent = indentation(start)
            ending = /(?:;[ \t]*|^#{indent})end\b/.match(@source, start)
            raise CompileError, "missing end for embedded runtime method" unless ending

            @skip_until = ending.end(0)
            start -= indent.bytesize if @source.match?(/\G[ \t]*(?:\r?\n|\z)/, @skip_until)
            @edits << [start, @skip_until, ""]
          elsif (match = ENDLESS.match(@source, start))
            @edits << [match.begin(1), match.end(1), ";"] << [match.end(0), match.end(0), "; end"]
          end
        end

        def replace_at(start, original, replacement)
          finish = start + original.bytesize
          @edits << [start, finish, replacement] if @source.byteslice(start...finish) == original
        end

        def rewrite_call(name, start, finish, previous)
          case name
          when "Data"
            start -= 2 if previous == "tCOLON3"
            @edits << [start, finish, "::Flexr::LegacyRubyRecord"] if @source.match?(/\G\.define\(/, finish)
          when "Ractor"
            replace_at(start, "Ractor.shareable?(dfa) ? dfa : Generated.shareable_dfa(dfa)", "Generated.shareable_dfa(dfa)")
          when "source"
            replace_at(finish, ".byteindex(", ".index(")
          when "match"
            @edits << [start, finish, "::Flexr::LegacyRubyMatch.wrap(match)"] if @source.match?(/\G\.(?:byteoffset|named_captures)\(/, finish)
          when "replay_capture_data"
            @edits << [start, finish, "::Flexr::LegacyRubyMatch.wrap(replay_capture_data)"] unless previous == "keyword_def"
          when "Fiber"
            replace_at(start, "Fiber.new(blocking: true)", "::Flexr::LegacyRubyFiber.start()") if @version == "2.5"
          when "filter_map", "to_h"
            rewrite_block(name, start, finish) if @version == "2.5" && ["'.'", "tANDDOT"].include?(previous)
          end
        end

        def rewrite_block(name, start, finish)
          ending = if @source.match?(/\G do\b/, finish)
            /^#{indentation(start)}end\b/.match(@source, finish)
          else
            /\G(?: \{[^\n{}]*\}|\(&:?\w+\))/.match(@source, finish)
          end
          return unless ending

          @edits << [start, finish, "map"] << [ending.end(0), ending.end(0), BLOCK_SUFFIXES.fetch(name)]
        end
      end
      private_constant :RuntimeRewriter

      def raise_error!(message, location, note: nil)
        diagnostic = Diagnostics.error("FLEXR-E035", "Ruby #{version}: #{message}", location: location, note: note)
        raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
      end
    end
  end
end
