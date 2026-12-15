# frozen_string_literal: true

module Flexr
  module Codegen
    class Recognizer < Base
      def source(parsed, backend:)
        validate!(parsed, backend)
        table = Table.new(compiled).generate
        accepts = table.fetch(:acc).map { |index| compiled.rules.fetch(index).action.fetch(1) unless index == -1 }
        body = <<~RUBY_SOURCE
          BYTE_CLASSES = #{literal(table.fetch(:ec))} #: Array[Integer]
          CLASS_COUNT = #{table.fetch(:classes)} #: Integer
          TRANSITIONS = #{literal(table.fetch(:nxt))} #: Array[Integer]
          ACCEPTS = #{literal(accepts)} #: Array[Symbol?]

          # @rbs (String input, Integer offset) -> [Symbol, Integer]?
          #    | [Result] (String input, Integer offset) { (Symbol, Integer) -> Result } -> Result?
          def self.match(input, offset)
            unless input.is_a?(::String) && offset.is_a?(::Integer)
              raise ::TypeError, "recognizer input must be a String and offset an Integer"
            end
            raise ::RangeError, "recognizer offset is outside the input" unless offset.between?(0, input.bytesize)

            state = #{table.fetch(:start)}
            cursor = ending = offset
            # @type var kind: Symbol?
            kind = nil
            while (byte = input.getbyte(cursor))
              state = TRANSITIONS[state * CLASS_COUNT + BYTE_CLASSES[byte]]
              break if state < 0

              cursor += 1
              if (accept = ACCEPTS[state])
                kind = accept
                ending = cursor
              end
            end
            return unless kind

            block_given? ? yield(kind, ending) : [kind, ending]
          end
        RUBY_SOURCE
        declarations = parsed.declarations
        lines = ["# frozen_string_literal: true", "# rbs_inline: enabled", "", Source.generated_notice(parsed.path)]
        declarations.each_with_index do |(kind, name), depth|
          kind = "module" if depth == declarations.length - 1
          lines << "#{'  ' * depth}#{kind} #{name}"
        end
        indent = "  " * declarations.length
        lines.concat(body.lines(chomp: true).map { |line| line.empty? ? line : indent + line })
        declarations.each_index.reverse_each { |depth| lines << "#{'  ' * depth}end" }
        "#{lines.join("\n")}\n"
      end

      private

      def validate!(parsed, backend)
        raise CompileError, "--recognizer requires nested module or class declarations" unless
          parsed.rule_file.simple_nesting? && parsed.declarations.none? { |_, name| name.include?("::") }
        raise CompileError, "--recognizer cannot include a custom lexer body" unless parsed.declarative_require_span
        raise CompileError, "--recognizer requires %encoding BINARY" unless parsed.config[:encoding] == Encoding::BINARY
        raise CompileError, "--recognizer supports only the initial lexer state" unless parsed.states.one?
        raise CompileError, "--recognizer requires a longest-match backend" if backend == :firstmatch
        raise CompileError, "--recognizer does not support empty matches" if parsed.config.dig(:options, :allow_empty_match)
        parsed.rules.each do |rule|
          raise CompileError, "--recognizer requires emit :TOKEN on rule #{rule.index} and does not support action blocks or skip" unless compiled.rules.fetch(rule.index).emit? && !rule.action_source
        end
        capabilities = Capabilities.derive(parsed, compiled, backend: backend)
        unsupported = capabilities.names - %i[longest priority]
        raise CompileError, "--recognizer does not support #{unsupported.to_a.join(', ')}" unless unsupported.empty?
      end

      def literal(values)
        rows = values.each_slice(16).map { |row| "  #{row.map(&:inspect).join(', ')}," }
        "[\n#{rows.join("\n")}\n].freeze"
      end
    end
  end
end
