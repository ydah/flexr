# frozen_string_literal: true

require "prism"
require_relative "../source/action_effects"
require_relative "../source/runtime_variables"

module Flexr
  module Export
    # Reads the token type and the state change of an action that also runs other Ruby code, such as `@depth += 1; push :nested`.
    # The calls that change the lexer must be statements of their own, and the other code must not reach the lexer: it can
    # use variables, call methods of other objects, and call methods of the lexer class that follow the same rules.
    class ActionCode
      READERS = %i[text line lineno byte_pos text_bytesize state filename captures last_location beginning_of_line? echo].freeze
      FUNCTIONS = %i[Array Complex Float Integer Rational String format p print puts raise sprintf warn].freeze
      JUMPS = [Prism::BreakNode, Prism::NextNode, Prism::RedoNode, Prism::RetryNode, Prism::ReturnNode].freeze
      REJECTED = [Prism::AliasMethodNode, Prism::ClassNode, Prism::DefNode, Prism::ForwardingSuperNode, Prism::ModuleNode, Prism::SelfNode,
                  Prism::SingletonClassNode, Prism::SuperNode, Prism::UndefNode, Prism::YieldNode].freeze
      private_constant :READERS, :FUNCTIONS, :JUMPS, :REJECTED

      def initialize(parsed)
        @source = parsed.source
        @effects = {}.compare_by_identity
        @checking = []
      end

      # The effect of the action, or nil when the code can change the lexer in another way.
      def effect(rule) = analyze(rule).first

      # The first code that can change the lexer in another way.
      def obstacle(rule) = analyze(rule).last

      # Whether the lexer class only adds code to `initialize` that does not reach the lexer.
      def plain_initializer? = catch(:obstacle) { method_checked?(:initialize) } == true

      private

      def analyze(rule)
        @effects[rule] ||= begin
          known = Source::ActionEffects.for_rule(rule, values: false)
          known ? [known, nil] : ruby_effect(rule)
        end
      end

      def ruby_effect(rule)
        obstacle = catch(:obstacle) do
          block = Prism.parse("proc #{rule.action_source}").value.statements.body.first.block
          steps = (block.body&.body || []).filter_map { |statement| step(statement) }
          return [Source::ActionEffects.combine(steps, rule.channel), nil]
        end
        [nil, obstacle]
      end

      def step(node)
        operation = node.name if node.is_a?(Prism::CallNode) && (node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode))
        arguments = node.arguments&.arguments || [] if operation
        name, *values = arguments
        case operation
        when :emit
          literal = name.is_a?(Prism::SymbolNode) || name.is_a?(Prism::StringNode)
          throw(:obstacle, node.slice) unless node.block.nil? && (literal || name.is_a?(Prism::NilNode) || name&.slice == "text")
          [*(name unless literal), *values].each { |value| check(value) }
          [:emit, (name.unescaped.to_sym if literal)]
        when :skip then [:skip]
        when :pop, :pop_state then [:pop]
        when :push, :push_state, :begin_state, :state=
          throw(:obstacle, node.slice) unless name.is_a?(Prism::SymbolNode) && values.empty?
          [Source::ActionEffects::STATE_OPERATIONS.fetch(operation), name.unescaped.to_sym]
        else check(node)
        end
      end

      def check(node, in_method: false)
        throw(:obstacle, node.slice) if REJECTED.any? { |type| node.is_a?(type) } || (!in_method && JUMPS.any? { |type| node.is_a?(type) }) ||
                                        (node.respond_to?(:name) && Source::RuntimeVariables.names.include?(node.name))
        if node.respond_to?(:receiver) && (node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode))
          throw(:obstacle, node.slice) unless node.is_a?(Prism::CallNode) && allowed?(node.name)
          node.compact_child_nodes.each { |child| check(child, in_method: in_method) unless child.equal?(node.receiver) }
        else
          node.compact_child_nodes.each { |child| check(child, in_method: in_method) }
        end
        nil
      end

      def allowed?(name)
        return READERS.include?(name) || FUNCTIONS.include?(name) unless methods.key?(name)

        method_checked?(name)
      end

      def method_checked?(name)
        definitions = methods.fetch(name)
        return false unless definitions.one?
        # A method that calls itself is correct if the rest of it is.
        return true if @checking.include?(name)

        @checking << name
        body = definitions.first.body
        statements = body.is_a?(Prism::StatementsNode) ? body.body : [body].compact
        statements = statements.grep_v(Prism::ForwardingSuperNode) if name == :initialize
        statements.each { |statement| check(statement, in_method: true) }
        true
      ensure
        @checking.delete(name)
      end

      def methods
        @methods ||= begin
          found = []
          queue = [Prism.parse(@source).value]
          while (node = queue.shift)
            found << node if node.is_a?(Prism::DefNode) && node.receiver.nil?
            queue.concat(node.compact_child_nodes)
          end
          found.group_by(&:name)
        end
      end
    end
  end
end
