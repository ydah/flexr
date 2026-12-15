# frozen_string_literal: true

module Flexr
  module Source
    module IsolatedRuntime
      module_function

      def render(source, runtime, parsed)
        declarations = parsed.declarations
        raise CompileError, "--isolate-runtime requires a lexer inside nested module or class declarations" if
          declarations.size < 2 || !parsed.rule_file.simple_nesting? || declarations.any? { |_, name| name.include?("::") }

        names = declarations.map(&:last)
        sibling = "#{names.pop}Runtime"
        path = "::#{names.join('::')}"
        setup = names.each_index.map do |depth|
          "#{declarations[depth].first} ::#{names.take(depth + 1).join('::')}\nend"
        end
        setup << "raise ::LoadError, \"#{path}::#{sibling} is already defined\" if #{path}.const_defined?(:#{sibling}, false)"
        path = "#{path}::#{sibling}"
        setup << rebind(runtime, path)
        Passthrough.insert_after_preamble(rebind(source, path, declarations), "#{setup.join("\n")}\n")
      end

      # Bind only references to the root Flexr constant, never symbols, strings
      # in user code, or qualified names such as Vendor::Flexr.
      def rebind(source, path, declarations = nil)
        parsed = Source.parse_ruby(source, feature: "--isolate-runtime")
        limit = lexer_end(parsed.declarations, declarations) if declarations
        edits = []
        previous = nil
        parsed.tokens.each do |token|
          location = token.location
          start = location.start_offset
          if token.symbol == "tCONSTANT" && location.slice == "Flexr" &&
             !%w[tSYMBEG tCOLON2 '.' tANDDOT].include?(previous&.symbol)
            raise CompileError, "--isolate-runtime cannot bind a Flexr reference outside the lexer class" if limit && start >= limit

            start = previous.location.start_offset if previous&.symbol == "tCOLON3"
            edits << [start, location.end_offset, path]
          elsif !declarations && token.symbol == "tSTRING_CONTENT" && location.slice.start_with?("Flexr::")
            # Module#name has no leading :: in the runtime's name checks.
            edits << [start, start + 5, path.delete_prefix("::")]
          end
          previous = token
        end
        result = source.b
        edits.sort.reverse_each { |first, last, value| result[first...last] = value.b }
        result.force_encoding(source.encoding)
      end

      def lexer_end(scopes, declarations)
        enclosing = scopes.first(declarations.size)
        unless enclosing.map(&:kind) == declarations.map { |kind, _| kind.to_sym } &&
               enclosing.each_cons(2).all? { |outer, inner| inner.location.end_offset < outer.location.end_offset }
          raise CompileError, "--isolate-runtime requires nested module or class declarations"
        end

        enclosing.last.location.end_offset
      end
    end
  end
end
