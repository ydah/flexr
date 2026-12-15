# frozen_string_literal: true

require "ruby_lsp/addon"
require "flexr/version"
require_relative "ranges"
require_relative "navigation"

RubyLsp::Addon.depend_on_ruby_lsp!("~> 0.26.11")

module RubyLsp
  module Flexr
    class Hover
      def initialize(builder, dispatcher)
        @builder = builder
        dispatcher.register(self, :on_call_node_enter)
      end

      def on_call_node_enter(node)
        return unless node.receiver.nil?

        if node.name == :keywords
          @builder.push("Keyword table. Exact spellings select a token type after a matching emit: rule wins.",
                        category: :documentation)
          return
        end
        return unless node.name == :rule

        keywords = node.arguments&.arguments&.last
        return unless keywords&.type == :keyword_hash_node

        sections = keywords.elements.filter_map do |option|
          next unless option.type == :assoc_node && option.key.type == :symbol_node

          case [option.key.value, option.value.type]
          when ["channel", :symbol_node]
            "Channel `#{option.value.slice}` preserves trivia. " \
              "Read it with `tokens(channels: :all)` or `leading_trivia` on structured tokens."
          when ["priority", :integer_node]
            "priority #{option.value.value} breaks equal-length matches. Higher priority wins, then source order."
          end
        end
        @builder.push(sections.join("\n\n"), category: :documentation) unless sections.empty?
      end
    end

    class Addon < ::RubyLsp::Addon
      def activate(global_state, _message_queue)
        @global_state = global_state
        @encoding = global_state.encoding
        @outline_builders = ObjectSpace::WeakKeyMap.new
      end

      def deactivate
        @global_state = nil
        @outline_builders = nil
      end

      def name
        "flexr"
      end

      def version
        ::Flexr::VERSION
      end

      def create_hover_listener(response_builder, _node_context, dispatcher)
        Hover.new(response_builder, dispatcher)
      end

      def create_definition_listener(builder, uri, context, _dispatcher)
        return unless specification_uri?(uri) && context.node && context.call_node && !context.surrounding_method

        source = context.node.location.source_lines.join
        specification = Navigation.specification_at(context.node, source, uri, @global_state)
        locations = specification&.state_definitions(context.node, context.call_node)
        return if locations.nil? || locations.empty?

        ranges = Ranges.new(source, @encoding)
        locations.each do |location|
          builder << Interface::Location.new(uri: uri.to_s, range: ranges.location(location))
        end
      end

      def create_completion_listener(builder, context, _dispatcher, uri)
        return unless specification_uri?(uri) && context.node && context.call_node && !context.surrounding_method

        source = context.node.location.source_lines.join
        specification = Navigation.specification_at(context.node, source, uri, @global_state)
        site = specification&.completion_site(
          context.node, context.call_node, source: source, recover_utf8: @encoding == Encoding::UTF_8
        )
        return unless site

        range = Ranges.new(source, @encoding).location(site.location)
        specification.token_names(excluding: site).each do |name|
          next unless name.start_with?(site.prefix)

          label = name.to_sym.inspect
          edit = Interface::TextEdit.new(range: range, new_text: label)
          builder << Interface::CompletionItem.new(label: label, kind: Constant::CompletionItemKind::ENUM_MEMBER, text_edit: edit)
        end
      end

      def create_document_symbol_listener(builder, dispatcher)
        @outline_builders[dispatcher] = builder
      end

      def create_code_lens_listener(_builder, uri, dispatcher)
        # Ruby LSP uses one dispatcher for these requests and passes the URI to the code lens hook.
        builder = @outline_builders.delete(dispatcher)
        Navigation::Outline.new(builder, dispatcher, @encoding) if builder && specification_uri?(uri)
      end

      private

      def specification_uri?(uri)
        uri.path&.end_with?(".flexr.rb")
      end
    end
  end
end
