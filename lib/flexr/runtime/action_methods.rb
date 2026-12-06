# frozen_string_literal: true

module Flexr
  module Runtime
    # Runtime lexers call Proc actions as methods, the call form of generated
    # lexers. A Proc becomes a method only when the change cannot be observed:
    # it takes no parameters, and its instructions do not leave the block
    # (return, break, throw), define methods, call super, yield, or ask for the
    # current method or binding. Other actions keep instance_exec, and every
    # action still runs through execute, so prepended hooks see each call.
    #
    # A user's instance_exec must still see every action. Methods are bound
    # only while BasicObject#instance_exec answers for the lexer and every
    # ancestor below Object is a lexer class or a module of Flexr, whose
    # changes the hooks below observe. When a lexer class, a module it gains,
    # or one lexer instance could override instance_exec, the class with its
    # subclasses or the instance goes back to instance_exec for good.
    module ActionMethods
      UNBOUND_INSTRUCTIONS = %i[throw definemethod definesmethod invokesuper invokesuperforward invokeblock].freeze
      UNBOUND_CALLS = %i[__method__ __callee__ binding eval send __send__ public_send method public_method].freeze
      private_constant :UNBOUND_INSTRUCTIONS, :UNBOUND_CALLS

      module_function

      # Defines one method per bindable action and the dispatcher that calls
      # it in a module of the runtime, so the class keeps no methods of its own
      # (incremental reuse treats those as user hooks). Every runtime class
      # gets its own module, so a subclass never reaches a parent's methods
      # through rule indexes it does not share.
      def bind(klass, rules)
        actions = Module.new
        actions.set_temporary_name("Flexr::Runtime::ActionMethods(#{klass.name || 'anonymous lexer'})")
        actions.include(Instance)
        bound = plain_instance_exec?(klass) ? bind_actions(actions, rules) : []
        actions.module_eval(dispatch_source(bound), __FILE__, __LINE__)
        klass.include(actions)
        actions
      end

      def bind_actions(actions, rules)
        rules.filter_map do |rule|
          next unless bindable?(rule.action)

          name = :"__flexr_action_#{rule.index}"
          actions.__send__(:define_method, name, &rule.action)
          actions.__send__(:private, name)
          rule.index
        end
      end

      def plain_instance_exec?(klass)
        basic_instance_exec?(klass) &&
          klass.ancestors.take_while { |ancestor| !ancestor.equal?(Object) }.all? do |ancestor|
            (ancestor.is_a?(Class) && ancestor.singleton_class.include?(DSL)) || plain_module?(ancestor)
          end
      end

      def basic_instance_exec?(klass)
        klass.instance_method(:instance_exec).owner.equal?(BasicObject)
      rescue NameError
        false
      end

      # A module of Flexr that neither defines nor inherits instance_exec.
      def plain_module?(mod)
        mod.ancestors.all? { |ancestor| ancestor.name&.start_with?("Flexr::") } &&
          !mod.method_defined?(:instance_exec) && !mod.private_method_defined?(:instance_exec)
      end

      # Sends a class or the instance behind a singleton class back to
      # instance_exec when it gains modules whose methods are not observed.
      def included(owner, modules)
        return if modules.all? { |mod| plain_module?(mod) }
        return owner.__flexr_exec_actions! unless owner.singleton_class?

        instance = owner.attached_object
        instance.__send__(:__flexr_exec_actions!) if instance.respond_to?(:__flexr_exec_actions!, true)
      end

      def dispatch_source(indexes)
        lines = ["def __flexr_action(rule)"]
        if indexes.empty?
          lines << "  instance_exec(&rule.action)"
        else
          lines << "  case rule.index"
          indexes.each { |index| lines << "  when #{Integer(index)} then __flexr_action_#{Integer(index)}" }
          lines.push("  else instance_exec(&rule.action)", "  end")
        end
        lines.push("end", "private :__flexr_action", "")
        lines.join("\n")
      end

      def bindable?(action)
        return false unless action.is_a?(Proc) && action.parameters.empty? && defined?(RubyVM::InstructionSequence)

        iseq = RubyVM::InstructionSequence.of(action)
        iseq ? plain?(iseq.to_a) : false
      end

      def plain?(node)
        case node
        when Array
          return false if UNBOUND_INSTRUCTIONS.include?(node.first)

          node.all? { |child| plain?(child) }
        when Hash
          !UNBOUND_CALLS.include?(node[:mid]) && node.each_value.all? { |child| plain?(child) }
        else true
        end
      end

      # Dispatches every action of a class or instance through instance_exec.
      module Exec
        private

        def __flexr_action(rule)
          instance_exec(&rule.action)
        end
      end

      # Instance hooks of every bound class. A singleton method, a singleton
      # module, or an extension can override instance_exec for one lexer.
      module Instance
        def initialize(...)
          # Catches overrides that Object, Kernel, or BasicObject gained after binding.
          self.class.__flexr_exec_actions! unless ActionMethods.basic_instance_exec?(self.class)
          super
        end

        def extend(*modules)
          super.tap { __flexr_exec_actions! unless modules.all? { |mod| ActionMethods.plain_module?(mod) } }
        end

        private

        def singleton_method_added(name)
          super
          __flexr_exec_actions! if name == :instance_exec
        end

        def singleton_method_undefined(name)
          super
          __flexr_exec_actions! if name == :instance_exec
        end

        def __flexr_exec_actions! = singleton_class.prepend(Exec)
      end

      module Binding
        def __flexr_reset!
          super
          @__flexr_actions_bound = nil
        end

        # Generated and projected lexers install their own compiled actions.
        def __flexr_set_compiled!(compiled)
          @__flexr_actions_bound = true
          super
        end

        # Replaces the dispatcher of this class and its subclasses with instance_exec.
        def __flexr_exec_actions!
          @__flexr_actions_bound.prepend(ActionMethods::Exec) if @__flexr_actions_bound.is_a?(Module)
          subclasses.each(&:__flexr_exec_actions!)
        end

        def include(*modules)
          super.tap { ActionMethods.included(self, modules) }
        end

        def prepend(*modules)
          super.tap { ActionMethods.included(self, modules) }
        end

        private

        def method_added(name)
          super
          __flexr_exec_actions! if name == :instance_exec
        end

        def method_undefined(name)
          super
          __flexr_exec_actions! if name == :instance_exec
        end

        def freeze_specification!
          super
          return if @__flexr_actions_bound || __flexr_generated?

          @__flexr_actions_bound = ActionMethods.bind(self, @__flexr_rules)
        end
      end
    end

    DSL.prepend(ActionMethods::Binding)
  end
end
