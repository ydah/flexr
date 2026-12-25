# frozen_string_literal: true

require_relative "oedipus_lex"

module Flexr
  class Importer
    # Reads the line-oriented format that the rexical gem accepts.
    module Rexical
      SECTION = /\A(option|inner|macro|rule|end)\b/
      BLOCK = /\A\{(.*?)\}\s*(?:#.*)?\z/m
      TRANSITION = /(?:self\.|@)state\s*=\s*(?:nil|:([A-Za-z_]\w*))/
      TEXT = /text(?:\.(?:to_[ifs]|to_sym|upcase|downcase|strip|chomp|chop)(?:\(\s*\))?|\[-?\d+(?:\.{2,3}-?\d+)?\])+/
      PAIR = /\[\s*(#{OedipusLex::KIND})\s*,\s*(#{TEXT}|#{OedipusLex::VALUE})\s*,?\s*\]/
      # One repeated character, alone or before lookahead.
      REPEATED = /\A(\\[^bBAzZGKkgpP1-9]|#{CLASS}|[^\\()\[\]{}|*+?^$])\*(?=\z|\(\?=)/
      ACTION = /\A(?:(#{TRANSITION})\s*(?:;\s*|\n\s*|\z))?(?:#{PAIR}|nil)?\s*;?\z/

      private

      def parse_rexical
        @flex = false
        @warnings << "Rexical uses first-match semantics; imported rules will use flexr longest-match semantics"
        sections = rexical_sections
        raise CompileError, "rexical specification has no rule section" unless sections.key?("rule")

        sections["option"].to_a.flat_map(&:split).each { |option| read_rexical_option(option) }
        sections["macro"].to_a.each { |line| read_rexical_macro(line) }
        read_rexical_rules(sections["rule"])
        warn_undefined_rexical_states
        warn_rexical_semantic_differences
        { "header" => "rexical header", "inner" => "rexical inner code", "footer" => "rexical footer" }.each do |name, label|
          text = sections[name].to_a.join
          add_comment_block(text, label) unless text.strip.empty?
        end
        warn_incomplete("inner code is not imported. Move it to the lexer class or parser") if sections["inner"]&.any? { |line| line.match?(/\S/) }
      end

      def rexical_sections
        section = "header"
        @source.each_line.with_object({}) do |line, sections|
          if section == "header" && (name = line[/\Aclass\s+([A-Z][\w:]*)/, 1])
            @class_name = name
            section = nil
          elsif section != "footer" && (heading = (section == "inner" ? line : line.lstrip)[SECTION, 1])
            section = heading unless heading == "end"
            section = (@class_name && line.start_with?("end") ? "footer" : nil) if heading == "end"
            sections[section] ||= [] if section
          elsif section
            (sections[section] ||= []) << line
          end
        end
      end

      def read_rexical_option(option)
        case option
        when /ignorecase/i then @caseless = true
        when /matcheos/i then warn_incomplete("unsupported rexical option matcheos. Write an <<EOF>> rule")
        end
      end

      # Rexical ends a macro at the first unescaped space or hash and pastes its text into later patterns.
      def read_rexical_macro(line)
        name, expression = line.strip.split(/\s+/, 2)
        return if expression.nil? || name.start_with?("#")

        @macros[name] = expand_rexical_macros(expression[/\A(?:\\.|[^\\# ])*/].gsub("\\ ", " "))
      end

      def expand_rexical_macros(pattern)
        @macros.reduce(pattern) { |result, (name, expression)| result.gsub("{#{name}}") { expression } }
      end

      def read_rexical_rules(lines)
        index = 0
        while index < lines.length
          line = normalize_rexical_line(lines[index]).strip
          index += 1
          next if line.empty? || line.start_with?("#")

          state, line = line.match(/\A(?::(\S+)\s+)?(.*)\z/m).captures
          pattern, action = split_rule_line(line)
          action, index = collect_action(action, lines, index) if action&.start_with?("{")
          add_rexical_rule(state, pattern, action)
        end
      end

      def add_rexical_rule(state, pattern, action)
        return warn_incomplete("rexical state #{state} has no pattern") unless pattern

        @states[state] = !state.match?(/\A[A-Z]/) if state
        # StringScanner anchors every rule at the scan position.
        expanded = expand_rexical_macros(pattern).sub(/\A(?:\^|\\A)/, "")
        # Rexical never gets past an empty match unless the action changes the state.
        expanded = expanded.sub(REPEATED, '\1+') unless action.to_s.match?(/\bstate\b/)
        check_rexical_pattern(expanded)
        @rules << { states: state ? [state.to_sym] : [], pattern: Importer.rule_pattern(expanded), raw_pattern: expanded,
                    action: translate_rexical_action(action) }
      end

      def check_rexical_pattern(pattern)
        # StringScanner hides the text before the scan position from \b and lookbehind.
        warn_incomplete("rexical rule /#{pattern}/ cannot see the text before its match, but a flexr rule can. Rewrite it") if
          pattern.match?(/\A(?:\\[bB]|\(\?<[=!])/)
        return unless Regexp::AST.nullable?(Regexp::Parser.new(pattern).parse)

        warn_incomplete("rexical rule /#{pattern}/ can match an empty string. Rewrite it to consume input")
      rescue CompileError => e
        help = e.diagnostic&.help
        warn_incomplete("rexical rule /#{pattern}/: #{e.message}#{" (#{help})" if help}")
      end

      def translate_rexical_action(action)
        return "skip" unless action&.start_with?("{")

        body = action.strip[BLOCK, 1]&.strip
        match = body && ACTION.match(body)
        # The C-style return actions that earlier importers accepted.
        return import_action(action) unless match
        return import_action(action) if match[2] && !match[3] && !body.match?(/\bnil\s*;?\z/)

        transition = "begin_state :#{match[2] || 'initial'}" if match[1]
        (@rexical_targets ||= []) << match[2] if match[2]
        emission = match[3] ? "emit(#{match[3]}, #{match[4]})" : ("skip" unless transition)
        [transition, emission].compact.join("; ")
      end

      def import_action(action)
        translated, complete = translate_action(action.strip)
        @complete = false unless complete
        translated
      end

      def warn_undefined_rexical_states
        (@rexical_targets.to_a.uniq - @states.keys).each do |name|
          warn_incomplete("rexical state #{name} has no rules")
          @states[name] = false
        end
      end
    end
  end
end
