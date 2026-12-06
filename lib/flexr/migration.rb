# frozen_string_literal: true

module Flexr
  module Migration
    module_function

    def diagnostics(parsed, target: "2.0")
      require "prism"
      case target
      when "2.0" then v2_diagnostics(parsed)
      when "3.0" then v3_diagnostics(parsed)
      else raise ArgumentError, "unsupported target: #{target.inspect}"
      end
    end

    def v2_diagnostics(parsed)
      result = [Diagnostics.info("FLEXR-I002", "v2.0 requires Ruby 3.4+; regenerate all generated lexers after upgrading",
                                 help: "review docs/migration-v2.md and consumer code; static checks cannot find all record mutations or initialization calls")]
      each_dsl_call(parsed) do |node|
        next unless node.name == :token_kind &&
          node.arguments&.arguments&.first.is_a?(Prism::SymbolNode) &&
          node.arguments.arguments.first.unescaped == "struct"

        result << Diagnostics.warning(
          "FLEXR-W020", "structured tokens and locations become immutable Data records in v2.0",
          location: [node.location.start_offset, node.location.end_offset],
          help: "replace field assignments with record.with(...); review consumer code and Struct-specific APIs"
        )
      end
      result
    end

    def v3_diagnostics(parsed)
      result = [Diagnostics.info(
        "FLEXR-I006", "v3.0 uses artifact schema 3 and runtime ABI 3; regenerate all generated lexers after upgrading",
        help: "review docs/migration-v3.md; standalone lexers embed their runtime and must be regenerated too"
      )]
      each_dsl_call(parsed) do |node|
        next unless node.name == :option

        node.arguments&.arguments&.each do |argument|
          next unless argument.is_a?(Prism::SymbolNode) && argument.unescaped == "experimental"

          result << Diagnostics.warning(
            "FLEXR-W026", "option :experimental is removed in flexr 3.0",
            location: [argument.location.start_offset, argument.location.end_offset],
            help: "delete :experimental; firstmatch and the other backends do not need it"
          )
        end
      end
      result
    end

    def each_dsl_call(parsed)
      visit = lambda do |node|
        return unless node

        if node.is_a?(Prism::CallNode) && node.receiver.nil? &&
            parsed.dsl_spans.include?([node.location.start_offset, node.location.end_offset])
          yield node
        end
        node.compact_child_nodes.each { |child| visit.call(child) }
      end
      visit.call(Prism.parse(parsed.source).value)
    end
  end
end
