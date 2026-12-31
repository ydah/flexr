# frozen_string_literal: true

require "prism"

module Flexr
  module Source
    # The instance variables that the runtime keeps in a lexer. Code in a rule file that assigns one can break the scanner.
    module RuntimeVariables
      WRITES = [Prism::InstanceVariableAndWriteNode, Prism::InstanceVariableOperatorWriteNode, Prism::InstanceVariableOrWriteNode,
                Prism::InstanceVariableTargetNode, Prism::InstanceVariableWriteNode].freeze
      # In these, an instance variable is not one of the lexer.
      OTHER_OBJECTS = [Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode].freeze
      private_constant :WRITES, :OTHER_OBJECTS

      module_function

      def names = @names ||= Class.new(Lexer).new("").instance_variables.freeze

      def diagnostics(ruby)
        nodes = [Prism.parse(ruby).value]
        lexer = nil
        while !lexer && (node = nodes.shift)
          lexer = node if node.is_a?(Prism::ClassNode) && node.superclass&.slice&.end_with?("Flexr::Lexer")
          nodes.concat(node.compact_child_nodes)
        end
        writes(lexer&.body).map do |write|
          first = write.location.start_offset
          Diagnostics.warning("FLEXR-W032", "#{write.name} is a variable of the Flexr runtime, and this assignment can break the lexer",
                              location: [first, first + write.name.length], help: "use another name")
        end
      end

      def writes(node, instance: false)
        return [] if node.nil? || OTHER_OBJECTS.any? { |type| node.is_a?(type) } || (node.is_a?(Prism::DefNode) && node.receiver)

        instance ||= node.is_a?(Prism::DefNode) || node.is_a?(Prism::BlockNode)
        found = instance && WRITES.any? { |type| node.is_a?(type) } && names.include?(node.name) ? [node] : []
        found + node.compact_child_nodes.flat_map { |child| writes(child, instance: instance) }
      end
      private_class_method :writes
    end
  end
end
