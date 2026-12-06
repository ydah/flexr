# frozen_string_literal: true

module Flexr
  module Source
    module IsolatedRuntime
      module_function

      def render(source, runtime, class_name)
        program = Prism.parse(source).value
        names = class_name.split("::")
        outer = program.statements.body.find { |node| declaration?(node, names.first) }
        node = outer
        setup = []
        enclosing = names[0...-1]
        enclosing.each_with_index do |name, depth|
          raise CompileError, "--isolate-runtime requires simple nested module or class declarations around the lexer" unless
            declaration?(node, name) && (!node.is_a?(Prism::ClassNode) || !node.superclass) && node.body&.body&.one?

          # Reopen each enclosing namespace so the embedded runtime can be defined at top level,
          # outside the lexical scope of constants defined by the host.
          kind = node.is_a?(Prism::ClassNode) ? "class" : "module"
          setup << "#{kind} ::#{enclosing.first(depth + 1).join('::')}\nend"
          node = node.body.body.first
        end
        raise CompileError, "--isolate-runtime requires a lexer inside nested module or class declarations" unless
          enclosing.any? && declaration?(node, names.last) && node.is_a?(Prism::ClassNode)

        sibling = "#{names.last}Runtime"
        namespace = "::#{enclosing.join('::')}"
        path = "#{namespace}::#{sibling}"
        setup << "raise ::LoadError, \"#{path} is already defined\" if #{namespace}.const_defined?(:#{sibling}, false)"
        setup << rebind(runtime, Prism.parse(runtime).value, path, runtime_names: true)
        prefix = "#{setup.join("\n")}\n"
        result = rebind(source, program, path, lexer_span: node.start_offset...node.end_offset)
        result.b.insert(outer.start_offset, prefix.b).force_encoding(source.encoding)
      end

      def declaration?(node, name)
        (node.is_a?(Prism::ModuleNode) || node.is_a?(Prism::ClassNode)) &&
          node.constant_path.is_a?(Prism::ConstantReadNode) && node.constant_path.name.to_s == name
      end

      def rebind(source, root, path, runtime_names: false, lexer_span: nil)
        nodes = [root]
        edits = []
        until nodes.empty?
          node = nodes.pop
          constant = node.is_a?(Prism::ConstantReadNode) || (node.is_a?(Prism::ConstantPathNode) && !node.parent)
          if constant && node.name == :Flexr
            raise CompileError, "--isolate-runtime cannot bind a Flexr reference outside the lexer class" if
              lexer_span && !lexer_span.cover?(node.start_offset)

            edits << [node.start_offset, node.end_offset, path]
          elsif runtime_names && node.is_a?(Prism::StringNode) && node.opening_loc && node.unescaped.start_with?("Flexr::")
            # Runtime eligibility checks also compare Module#name, which omits the leading ::.
            name = path.delete_prefix("::") + node.unescaped.delete_prefix("Flexr")
            edits << [node.start_offset, node.end_offset, name.dump]
          end
          nodes.concat(node.compact_child_nodes)
        end
        result = source.b
        edits.sort.reverse_each { |first, last, replacement| result[first...last] = replacement.b }
        result.force_encoding(source.encoding)
      end
    end
  end
end
