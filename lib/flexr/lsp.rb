# frozen_string_literal: true

require "optparse"
require_relative "lsp/document"
require_relative "lsp/transport"

module Flexr
  module LSP
    TOKEN_TYPES = %w[
      namespace type class enum interface struct typeParameter parameter variable property enumMember event
      function method macro keyword modifier comment string number regexp operator decorator
    ].freeze

    module_function

    def command(arguments, input:, out:, err:)
      paths = []
      map = nil
      pure_actions = false
      OptionParser.new do |options|
        options.require_exact = true
        options.on("--spec PATH") { |path| paths << [:spec, path] }
        options.on("--generated PATH") { |path| paths << [:generated, path] }
        options.on("--token-map PATH") { |path| map = path }
        options.on("--pure-actions") { pure_actions = true }
      end.parse!(arguments)
      raise ArgumentError, "unexpected argument: #{arguments.first}" unless arguments.empty?
      raise ArgumentError, "provide one --spec or --generated path" unless paths.one?
      raise ArgumentError, "--token-map is required" unless map

      mapping = token_map(JSON.parse(File.binread(map)))
      previous_stdout = $stdout
      $stdout = err
      mode, path = paths.first
      lexer = load_lexer(path, generated: mode == :generated)
      unknown = unknown_actions(path) if mode == :spec && !pure_actions
      pure_actions ||= unknown == []
      spec = lexer.__flexr_spec
      raise ArgumentError, "LSP requires a UTF-8 lexer" unless spec.encoding == Encoding::UTF_8

      if !pure_actions && spec.rules.any? { |rule| !rule.emit? && !rule.skip? }
        actions = unknown ? "the actions at #{unknown.join(', ')}" : "Ruby actions"
        err.puts "flexr lsp: #{actions} require full scans. Use --pure-actions for actions that are safe to reuse."
      end
      Server.new(lexer, mapping, Transport.new(input, out), err, pure_actions: pure_actions).run
    rescue JSON::ParserError, OptionParser::ParseError => e
      raise ArgumentError, e.message
    ensure
      $stdout = previous_stdout if previous_stdout
    end

    def usage(out, status: 0)
      out.puts "Usage: flexr lsp (--spec SPEC | --generated LEXER.rb) --token-map PATH [--pure-actions]"
      status
    end

    def load_lexer(path, generated: false)
      unless generated
        raise ArgumentError, "--spec requires a .flexr, .l or .lex rule file" unless Source.rule_file?(path)

        parsed = Source.read(path)
        return Source.load_lexer(parsed.source, parsed.class_name, path: path)
      end

      before = ObjectSpace.each_object(Class).select { |klass| klass < Lexer }
      load File.expand_path(path)
      added = ObjectSpace.each_object(Class).select { |klass| klass < Lexer } - before
      raise ArgumentError, "#{path} must define one Flexr::Lexer class" unless added.one?
      raise ArgumentError, "--generated requires a generated lexer" unless added.first.__flexr_generated?

      added.first
    end

    # The places of actions that do more than emit, skip, or change the state, or whose values read more than the matched text.
    def unknown_actions(path)
      parsed = Source.read(path)
      text = File.binread(path)
      rules = parsed.rules.select { |rule| rule.bind_action && !Source::ActionEffects.value_steps(rule) }
      rules.map { |rule| text.byteslice(0, parsed.rule_file.original_span(rule.span).first).count("\n") + 1 }.uniq.map { |line| "#{path}:#{line}" }
    end

    def token_map(mapping)
      raise ArgumentError, "token map must contain tokens and channels objects" unless mapping.is_a?(Hash) && (mapping.keys - %w[tokens channels]).empty?

      %w[tokens channels].to_h do |group|
        entries = mapping.fetch(group, {})
        raise ArgumentError, "token map #{group} must be an object" unless entries.is_a?(Hash)

        keys = {}
        entries.each do |name, type|
          index = TOKEN_TYPES.index(type)
          raise ArgumentError, "unknown LSP token type #{type.inspect}" unless index

          keys[name] = keys[name.to_sym] = index
        end
        [group, keys.freeze]
      end.freeze
    end

    class Server
      def initialize(lexer, mapping, transport, err, pure_actions:)
        @lexer = lexer
        @mapping = mapping
        @transport = transport
        @err = err
        @pure_actions = pure_actions
        @documents = {}
        @diagnostics = {}
      end

      def run
        loop do
          request = @transport.read
          return 0 if request == :eof
          return @shutdown ? 0 : 1 if request.is_a?(Hash) && request["method"] == "exit"

          dispatch(request)
        rescue JSON::ParserError
          error(nil, -32_700, "invalid JSON")
        end
      rescue Transport::FrameError => e
        @err.puts "flexr lsp: #{e.message}"
        1
      end

      private

      def dispatch(request)
        unless request.is_a?(Hash) && request["jsonrpc"] == "2.0" && request["method"].is_a?(String)
          error(nil, -32_600, "invalid request")
          return
        end

        id = request["id"]
        params = request.fetch("params", {})
        raise ArgumentError, "params must be an object" unless params.is_a?(Hash)

        method = request.fetch("method")
        if method == "initialize" && !@encoding
          result = initialize_client(params)
        elsif !@encoding
          return error(id, -32_002, "server not initialized") if request.key?("id")
        elsif @shutdown
          return error(id, -32_600, "server already shut down") if request.key?("id")
        else
          result = handle(method, params)
          return error(id, -32_601, "method not found") if result == :unknown && request.key?("id")
        end
        @transport.write(jsonrpc: "2.0", id: id, result: result) if request.key?("id")
      rescue ArgumentError, KeyError, TypeError => e
        request.key?("id") ? error(id, -32_602, e.message) : @err.puts("flexr lsp: #{e.message}")
      rescue StandardError => e
        request.key?("id") ? error(id, -32_603, e.message) : @err.puts("flexr lsp: #{e.message}")
      end

      def initialize_client(params)
        supported = params.dig("capabilities", "general", "positionEncodings") || []
        @encoding = supported.find { |item| TextPositions::ENCODINGS.include?(item) } || "utf-16"
        {
          capabilities: {
            positionEncoding: @encoding,
            textDocumentSync: { openClose: true, change: 2 },
            semanticTokensProvider: { legend: { tokenTypes: TOKEN_TYPES, tokenModifiers: [] },
                                      full: { delta: true }, range: true }
          },
          serverInfo: { name: "flexr", version: Flexr::VERSION }
        }
      end

      def handle(method, params)
        case method
        when "shutdown"
          @shutdown = true
          nil
        when "initialized" then nil
        when "textDocument/didOpen"
          document = params.fetch("textDocument")
          uri = document.fetch("uri")
          @documents[uri] = Document.new(@lexer, document, @encoding, @mapping, pure_actions: @pure_actions)
          publish_diagnostics(uri)
        when "textDocument/didChange"
          identifier = params.fetch("textDocument")
          uri = identifier.fetch("uri")
          document = @documents.fetch(uri)
          version = identifier.fetch("version")
          raise ArgumentError, "document version must increase" unless version.is_a?(Integer) && version > document.version

          @documents[uri] = document.change(params.fetch("contentChanges"), version)
          publish_diagnostics(uri)
        when "textDocument/didClose"
          uri = params.fetch("textDocument").fetch("uri")
          @documents.delete(uri)
          @diagnostics.delete(uri)
          notify("textDocument/publishDiagnostics", { uri: uri, diagnostics: [] })
        when "textDocument/semanticTokens/full"
          document(params).full
        when "textDocument/semanticTokens/full/delta"
          document(params).delta(params.fetch("previousResultId"))
        when "textDocument/semanticTokens/range"
          document(params).range(params.fetch("range"))
        else :unknown
        end
      end

      def document(params)
        document = @documents.fetch(params.fetch("textDocument").fetch("uri"))
        raise "the lexer raised #{document.failure.class}: #{document.failure.message}" if document.failure

        document
      end

      def publish_diagnostics(uri)
        document = @documents.fetch(uri)
        @err.puts "flexr lsp: #{document.failure.message}" if document.failure
        diagnostics = document.diagnostics
        return if @diagnostics[uri] == diagnostics

        @diagnostics[uri] = diagnostics
        notify("textDocument/publishDiagnostics", { uri: uri, version: document.version, diagnostics: diagnostics })
      end

      def notify(method, params)
        @transport.write(jsonrpc: "2.0", method: method, params: params)
      end

      def error(id, code, message)
        @transport.write(jsonrpc: "2.0", id: id, error: { code: code, message: message })
      end
    end
  end
end
