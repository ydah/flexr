# frozen_string_literal: true

module Flexr
  module Codegen
    class RubyRegexp
      ALL_BYTES = (1 << 256) - 1
      CONTROL_FLOW = %i[break_node next_node redo_node retry_node return_node super_node forwarding_super_node yield_node].freeze
      SUPPORTED_DECLARATIONS = %w[rule state all_states on_eof encoding].freeze
      private_constant :ALL_BYTES, :CONTROL_FLOW, :SUPPORTED_DECLARATIONS

      def initialize(parsed)
        @parsed = parsed
        @encoding = parsed.config.fetch(:encoding)
        @regexp_slots = {}
      end

      def source
        validate!
        edits = @parsed.dsl_edits.map { |first, last, _| [first, last, ""] }
        edits.concat(@parsed.flexr_require_spans.map { |span| [*span, ""] })
        edits << [*@parsed.superclass_span, "::Object"]
        offset = @parsed.first_dsl_offset
        indentation = Source::Passthrough.indentation(@parsed.source, offset)
        payload = "include(::Module.new do\n#{indent(runtime, 2)}end)\n"
        payload = payload.gsub(/(?<=\n)(?=[^\n])/, indentation)
        result = Source::Passthrough.rewrite(@parsed.source, edits, insertion: offset, payload: payload)
        notice = Source.generated_notice(@parsed.path)
        notice << "\nraise LoadError, \"flexr requires Ruby 3.4 or newer\" if RUBY_VERSION < \"3.4\"\n"
        notice << "require \"strscan\"\n"
        Source::Passthrough.insert_after_preamble(result, notice)
      end

      private

      def validate!
        @parsed.dsl_edits.each do |first, last, _|
          declaration = @parsed.source.byteslice(first...last)[/\A[a-z_]+/]
          next if declaration.nil? || SUPPORTED_DECLARATIONS.include?(declaration)

          unsupported!("does not support #{declaration}", [first, last])
        end
        return unless @parsed.uses_rule_sets || @parsed.uses_patterns || @parsed.uses_input_stack ||
                      @parsed.uses_delegation || @parsed.uses_dynamic_delimiters || @parsed.uses_reject

        unsupported!("requires plain StringScanner rules and array tokens")
      end

      def runtime
        template = File.read(File.join(__dir__, "ruby_regexp_runtime.rb.template"))
        substitutions = {
          "RUBY_REGEXP_ENCODING" => @encoding.name.dump,
          "RUBY_REGEXP_STATES" => @parsed.states.keys.inspect,
          "RUBY_REGEXP_EOF_STATES" => @parsed.eof_action_sources.keys.inspect,
          "RUBY_REGEXP_SCAN" => "case __flexr_state\n#{indent(state_branches, 6)}      end",
          "RUBY_REGEXP_EOF" => eof_method
        }
        template.gsub(/RUBY_REGEXP_[A-Z_]+/) { |placeholder| substitutions.fetch(placeholder) }
      end

      def eof_method
        branches = @parsed.eof_action_sources.map do |state, (action, location)|
          "  when #{state.inspect}\n#{indent("#{action_body(action, location)}\n", 4)}"
        end
        return "" if branches.empty?

        "def __flexr_eof(state)\n  case state\n#{branches.join}  end\nend"
      end

      def state_branches
        branches = @parsed.rules.to_h do |rule|
          unsupported!("does not support channels, priority, emits or token filters", rule.span) if rule.channel || rule.priority != 0 || rule.emits || rule.after_token || rule.not_after_token
          rows = rule.patterns.map do |pattern|
            regexp = regexp_pattern(pattern)
            condition, action = scan_branch(rule, regexp)
            bytes = prefix_bytes(regexp) if @encoding == Encoding::BINARY
            [condition, action, bytes]
          end
          [rule, rows]
        end
        @parsed.states.map do |state, config|
          rules = @parsed.rules.select do |rule|
            rule.states.include?(state) || (config[:inclusive] && rule.states.include?(:initial))
          end
          patterns = rules.flat_map { |rule| branches.fetch(rule) }
          chain = @encoding == Encoding::BINARY ? byte_dispatch(patterns) : scan_chain(patterns)
          "when #{state.inspect}\n#{indent(chain, 2)}"
        end.join
      end

      def scan_chain(patterns)
        return "false\n" if patterns.empty?

        branches = patterns.each_with_index.map do |(condition, action), index|
          "#{index.zero? ? 'if' : 'elsif'} #{condition}\n#{indent(action, 2)}"
        end
        "#{branches.join}else\n  false\nend\n"
      end

      def byte_dispatch(patterns)
        fallback_count = patterns.reverse_each.take_while { |_, _, bytes| bytes == ALL_BYTES }.size
        dispatched = patterns.take(patterns.length - fallback_count)
        by_byte = Array.new(256) { [] }
        dispatched.each do |branch|
          bytes = branch.last
          by_byte.each_with_index { |candidates, byte| candidates << branch if bytes[byte] == 1 }
        end
        groups = by_byte.each_index.group_by { |byte| by_byte.fetch(byte) }
        return scan_chain(patterns) if groups.one?

        default = groups.max_by { |_candidates, bytes| bytes.length }.first
        branches = groups.filter_map do |candidates, bytes|
          next if candidates == default

          "when #{bytes.join(', ')}\n#{indent(scan_chain(candidates), 2)}"
        end
        code = "case __flexr_byte\n#{branches.join}else\n#{indent(scan_chain(default), 2)}end"
        return "#{code}\n" if fallback_count.zero?

        "#{code} || #{scan_chain(patterns.last(fallback_count))}"
      end

      # Unknown Ruby regexp constructs keep the rule in every byte bucket.
      def prefix_bytes(pattern)
        return ALL_BYTES if pattern.casefold? || !pattern.source.ascii_only? || pattern.source.match?(/\(\?[imx-]*i/)

        node = Regexp::Parser.new(pattern.source, options: pattern.options, encoding: Encoding::BINARY).parse
        bits, nullable = first_bytes(node)
        nullable ? ALL_BYTES : bits
      rescue CompileError, RegexpError
        ALL_BYTES
      end

      def first_bytes(node)
        case node
        when Regexp::AST::ByteRange, Regexp::AST::CodepointRange
          [byte_mask(node.lo, node.hi), false]
        when Regexp::AST::CharClass
          return [ALL_BYTES, true] unless node.ranges.all? { |lo, hi| lo.is_a?(Integer) && hi.is_a?(Integer) }

          bits = node.ranges.reduce(0) { |mask, (lo, hi)| mask | byte_mask(lo, hi) }
          [node.negated ? ALL_BYTES & ~bits : bits, false]
        when Regexp::AST::Seq
          node.children.reduce([0, true]) do |(bits, _), child|
            child_bits, nullable = first_bytes(child)
            break [bits | child_bits, false] unless nullable

            [bits | child_bits, true]
          end
        when Regexp::AST::Alt
          node.children.reduce([0, false]) do |(bits, can_be_empty), child|
            child_bits, nullable = first_bytes(child)
            [bits | child_bits, can_be_empty || nullable]
          end
        when Regexp::AST::Repeat
          return [0, true] if node.maximum&.zero?

          bits, nullable = first_bytes(node.child)
          [bits, nullable || node.minimum.zero?]
        when Regexp::AST::Star
          [first_bytes(node.child).first, true]
        when Regexp::AST::NamedCapture
          first_bytes(node.child)
        when Regexp::AST::Empty, Regexp::AST::Anchor, Regexp::AST::Lookahead, Regexp::AST::Lookbehind
          [0, true]
        else
          [ALL_BYTES, true]
        end
      end

      def byte_mask(lo, hi)
        return 0 if lo > 255

        ((1 << ([hi, 255].min - lo + 1)) - 1) << lo
      end

      def scan_branch(rule, regexp)
        validate_encoding!(regexp, rule)
        matcher = rule.trailing ? with_context(regexp, rule) : regexp
        action = case rule.action
        when :skip then ""
        when Array then "emit(#{rule.action.fetch(1).inspect})\n"
        else "#{action_body(rule.action, rule.span)}\n"
        end
        names = regexp.names
        unless names.empty?
          action = "@__flexr_capture_names = #{names.inspect}\nbegin\n" << indent(action, 2)
          action << "ensure\n  @__flexr_capture_names = @__flexr_captures = nil\nend\n"
        end
        condition = "(@__flexr_size = __flexr_scanner.skip(#{regexp_expression(matcher)}))"
        [condition, "@__flexr_position = @__flexr_start + @__flexr_size\n#{action}true\n"]
      end

      def with_context(regexp, rule)
        context = regexp_pattern(rule.trailing)
        validate_encoding!(context, rule)
        probe = "(?:)|#{context}".force_encoding(@encoding)
        unsupported!("trailing context cannot capture", rule.span) unless ::Regexp.new(probe, context.options).match("").size == 1

        source = "#{regexp}(?=#{context})".force_encoding(@encoding)
        encoding_flags = ::Regexp::FIXEDENCODING | ::Regexp::NOENCODING
        ::Regexp.new(source, (regexp.options | context.options) & encoding_flags)
      rescue RegexpError => e
        unsupported!(e.message, rule.span)
      end

      def validate_encoding!(regexp, rule)
        return unless regexp.fixed_encoding? && regexp.encoding != @encoding

        unsupported!("requires a pattern compatible with #{@encoding}", rule.span)
      end

      def regexp_expression(regexp)
        literal = regexp.inspect
        return literal unless literal.match?(/[\r\n]|#[{@$]/)

        slot = @regexp_slots[regexp] ||= @regexp_slots.size
        source = regexp.source
        encoded = "#{source.dump}.dup.force_encoding(#{source.encoding.name.dump})"
        "(@__flexr_regexp_#{slot} ||= ::Regexp.new(#{encoded}, #{regexp.options}))"
      end

      def regexp_pattern(pattern)
        return pattern if pattern.is_a?(::Regexp)

        ::Regexp.new(::Regexp.escape(pattern))
      end

      def action_body(action, location = nil)
        block = ::Prism.parse(action).value.statements.body.first.block
        body = block.body&.slice || "nil"
        unsupported!("requires a single-line Ruby action; move multiline Ruby into a helper", location) if body.include?("\n") || block.breadth_first_search { |node| node.respond_to?(:opening_loc) && node.opening_loc&.slice&.start_with?("<<") }

        invalid = block.parameters || block.breadth_first_search do |node|
          CONTROL_FLOW.include?(node.type) || (node.respond_to?(:name) && node.name.to_s.match?(/\A@?__flexr_/))
        end
        unsupported!("requires a parameterless Ruby action without nonlocal control flow or reserved names", location) if invalid

        return body if block.locals.empty?

        "nil.tap do\n#{indent("#{body}\n", 2)}end"
      end

      def indent(source, spaces)
        prefix = " " * spaces
        source.lines.map { |line| line == "\n" ? line : "#{prefix}#{line}" }.join
      end

      def unsupported!(reason, location = nil)
        diagnostic = Diagnostics.error("FLEXR-E018", "--ruby-regexp #{reason}", location: location)
        raise CompileError.new(diagnostic.message, diagnostic: diagnostic)
      end
    end
  end
end
