# frozen_string_literal: true

module Flexr
  module Source
    module ActionEffects
      Effect = Data.define(:action, :token, :channel, :state_operations)
      STATE_OPERATIONS = {
        push: :push, push_state: :push, pop: :pop, pop_state: :pop,
        begin_state: :begin_state, :state= => :begin_state
      }.freeze

      ENTERED_STATE = /(?:\A|[;{\n]|\s[?:]\s|&&|\|\||\b(?:then|else|do|and|or)\b)\s*(?:(?:self\.)?(?:push_state|push|begin_state)(?:[ \t]+|\([ \t]*)|self\.state[ \t]*=[ \t]*):([a-zA-Z_]\w*)/
      # A value that only reads the matched text, so it cannot change the lexer.
      ARGUMENT = /-?\d+|"[^"\\#]*"|'[^'\\]*'/
      ARGUMENTS = /#{ARGUMENT}(?:\s*(?:,|\.{2,3})\s*#{ARGUMENT}|\s*\.{2,3})?|\.{2,3}\s*#{ARGUMENT}/
      TEXT = /text(?:\.(?:to_(?:[ifrcs]|sym)|(?:up|down|swap)case|capitalize|[lr]?strip|chomp|chop|hex|oct|length|(?:byte)?size|reverse|g?sub|(?:byte)?slice|delete(?:_prefix|_suffix)?|tr)\b(?:\(\s*(?:#{ARGUMENTS})?\s*\))?|\[#{ARGUMENTS}\])*/
      VALUE = /#{TEXT}|(?:Integer|Float)\(\s*#{TEXT}\s*(?:,\s*\d+\s*)?\)|"(?:[^"\\#]|\\.|\#\{#{TEXT}\})*"|'[^'\\]*'|:\w+|-?\d[\d_.]*(?:[eE][+-]?\d+)?|-?0[xob]\h+|true|false|nil/
      EMISSION = /\Aemit(?:\s+|\(\s*):([a-zA-Z_]\w*)(?:,\s*text)?\s*\)?\z/
      VALUE_EMISSION = /\Aemit(?:\s+|\(\s*):([a-zA-Z_]\w*)(?:\s*,\s*(#{VALUE}))?\s*\)?\z/
      # ponytail: an action that defines a lambda or a method is not checked, because it can return there.
      RETURN = /\A(?!.*(?:->|\b(?:lambda|def|define_method)\b)).*?(?:[;{\n]|\b(?:then|else|and|or)\b)\s*return\b(?!:)/m
      # A token type without emit.
      BARE_SYMBOL = /\A(?:proc)?\{?\s*:([a-zA-Z_]\w*)\s*;?\s*\}?\z/
      # Comments with no quote before them, so that a # in a string stays.
      COMMENT = /^([^"'#\n]*)#.*/
      # Text up to a ; or a line break outside a string.
      STATEMENT = /(?:"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|[^;\n])+/
      private_constant :COMMENT, :STATEMENT, :ENTERED_STATE, :RETURN, :BARE_SYMBOL, :ARGUMENT, :ARGUMENTS, :TEXT, :VALUE, :EMISSION, :VALUE_EMISSION

      module_function

      # Only recognize operations whose effects are known. Copy all other actions verbatim.
      def steps(source, values: false)
        emission = values ? VALUE_EMISSION : EMISSION
        steps = source.gsub(COMMENT, '\1').scan(STATEMENT).reject { |statement| statement.strip.empty? }.map do |statement|
          case statement.strip
          when emission
            [:emit, *::Regexp.last_match.captures.compact.then { |type, value| [type.to_sym, *(value unless value == "text")] }]
          when "skip" then [:skip]
          when "pop", "pop_state" then [:pop]
          when /\A(push_state|push|begin_state)(?:\s+|\(\s*):([a-zA-Z_]\w*)\s*\)?\z/
            [STATE_OPERATIONS.fetch(::Regexp.last_match(1).to_sym), ::Regexp.last_match(2).to_sym]
          end
        end
        steps if steps.all?
      end

      # Like the action_steps of a rule, with the source of an emitted value that only reads the matched text.
      def value_steps(rule)
        rule.action_steps || steps(rule.action_source[/\A\{(.*)\}\z/m, 1].to_s, values: true)
      end

      def state_help(name, states, format = ":%s")
        return "write #{format % :initial} for the state in which a lexer starts" if name.to_s == "INITIAL"

        similar_help(name, states, format) || "declare the state with %x or %s, or correct its name"
      end

      def similar_help(name, names, format)
        similar = DidYouMean::SpellChecker.new(dictionary: names).correct(name).first if defined?(DidYouMean::SpellChecker)
        "did you mean #{format % similar}?" if similar
      end

      # Warns instead of failing: Ruby text cannot show whether the statement runs.
      def action_diagnostics(parsed)
        actions = parsed.rules.select(&:bind_action).map { |rule| [rule.action_source, rule.span] }
        (actions + parsed.eof_action_sources.values).flat_map do |source, span|
          known = steps(source[/\A(?:proc)?\{(.*)\}\z/m, 1].to_s, values: true)
          entered = known ? known.filter_map { |name, state| state unless name == :emit }.uniq : source.scan(ENTERED_STATE).flatten.uniq
          undefined = entered.reject { |name| parsed.states.key?(name.to_sym) }.map do |name|
            Diagnostics.warning("FLEXR-W028", "action enters undefined state :#{name}", location: span,
                                                                                        help: state_help(name, parsed.states.keys))
          end
          if (name = source[BARE_SYMBOL, 1])
            undefined << Diagnostics.warning("FLEXR-W031", "action has no effect; the matched text is skipped", location: span,
                                                                                                               help: "write emit :#{name} to return a token, or skip")
          end
          next undefined if known || !source.match?(RETURN)

          undefined << Diagnostics.warning("FLEXR-W030", "return in an action raises LocalJumpError", location: span,
                                                                                                      help: "write emit :TOKEN to return a token, or next to leave the action")
        end
      end

      # States whose name no Ruby code in the file mentions. Other files can still enter them.
      def unentered_state_diagnostics(parsed)
        code = [*parsed.rules.select(&:bind_action).map(&:action_source), *parsed.eof_action_sources.values.map(&:first), parsed.rule_file.body]
        parsed.states.filter_map do |name, attributes|
          next if name == :initial || code.any? { |source| source.match?(/\b#{name}\b/) }

          Diagnostics.info("FLEXR-I009", "nothing in this file enters state :#{name}", location: attributes[:location],
                                                                                       help: "enter it with push :#{name} in an action, or remove it")
        end
      end

      # With values: false, an action that emits another value than the text still has a known effect.
      def for_rule(rule, values: true)
        if rule.bind_action
          steps = values ? rule.action_steps : value_steps(rule)
          return unless steps

          combine(steps, rule.channel)
        elsif rule.action == :skip
          effect([:skip], nil, [])
        elsif rule.action.is_a?(Array)
          effect(rule.action, rule.channel, [])
        else
          effect([:emit, nil], rule.channel, [])
        end
      end

      def combine(steps, channel)
        emission = steps.reverse_each.find { |step| %i[emit skip].include?(step.first) }
        operations = steps.reject { |step| %i[emit skip].include?(step.first) }
        effect(emission || [:skip], channel, operations)
      end

      def effect(emission, channel, operations)
        action, token = emission
        Effect.new(action: action, token: token, channel: (channel if action == :emit),
                   state_operations: operations.map(&:freeze).freeze)
      end
    end
  end
end
