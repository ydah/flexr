# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../generator"
require_relative "../javascript"

module Flexr
  module JavaScript
    # Runs the same inputs through the generated Ruby lexer and the generated
    # JavaScript module and compares token kinds, byte ranges, text, values,
    # the final lexical state, and the byte position of any error.
    class Conformance
      ERROR_MODES = %i[raise token panic].freeze
      RUNNER = File.expand_path("runner.mjs", __dir__)
      RUBY_RUNNER = <<~RUBY
        require "json"
        path, class_name, result_path = ARGV
        request = JSON.parse(STDIN.binmode.read)
        require "flexr"
        load path
        klass = class_name.split("::").reject(&:empty?).inject(Object) { |scope, name| scope.const_get(name, false) }
        encode = lambda do |value|
          case value
          when nil then { null: true }
          when true, false then { b: value }
          when Symbol then { sym: value.to_s }
          when Integer then value.abs <= (2**53) - 1 ? { n: value } : { integer: value.to_s }
          when Float
            if !value.finite?
              { number: value.to_s }
            elsif value.zero? && (1.0 / value).negative?
              { number: "-0" }
            else
              { n: value }
            end
          when String
            utf8 = value.dup.force_encoding(Encoding::UTF_8)
            utf8.valid_encoding? ? { s: utf8 } : { bytes: value.bytes }
          else { ruby: value.inspect }
          end
        end
        outcomes = request.fetch("cases").map do |item|
          raw = item.fetch("input")
          input = (raw.is_a?(String) ? raw.dup : raw.fetch("bytes").pack("C*")).force_encoding(Encoding::UTF_8)
          lexer = klass.new(input, error_mode: item.fetch("error_mode").to_sym)
          lexer.begin_state(item.fetch("state").to_sym)
          lexer.instance_variable_set(:@__flexr_all_channels, true) if item.fetch("channels") == "all"
          token_data = lambda do |token|
            location = token.location
            start, ending = location.byte_begin, location.byte_end
            text = input.byteslice(start...ending).force_encoding(Encoding::UTF_8).scrub("�")
            [token.type&.to_s, start, ending, encode.call(token.value), text, token.channel.to_s,
             token.leading_trivia.map { |part| token_data.call(part) }]
          end
          tokens = []
          error = begin
            while (token = lexer.next_token)
              tokens << token_data.call(token)
            end
            nil
          rescue StandardError => e
            code = e.code if e.respond_to?(:code)
            code ||= e.diagnostic&.code if e.respond_to?(:diagnostic)
            { class: e.class.name, code: code, byte_pos: (e.byte_pos if e.respond_to?(:byte_pos)), message: e.message }
          end
          { tokens: tokens, state: lexer.state.to_s, error: error }
        end
        File.binwrite(result_path, JSON.generate(outcomes))
      RUBY

      def initialize(spec, options: {})
        @spec = File.expand_path(spec)
        @options = options.except(:target, :standalone, :target_ruby, :profile, :lrama_grammar, :token_kind)
      end

      # cases: [{state:, input:}] where input is a String or {"bytes" => [...]}.
      def compare(cases, error_modes: ERROR_MODES, channels: :default, transform: nil)
        runs = cases.flat_map do |item|
          input = request_input(item.fetch(:input))
          error_modes.map { |mode| { state: item.fetch(:state).to_s, input: input, error_mode: mode.to_s, channels: channels.to_s } }
        end
        ruby, js = Dir.mktmpdir("flexr-js-conformance-") do |directory|
          [run_ruby(directory, runs), run_js(directory, runs, transform)]
        end
        mismatches = runs.each_with_index.filter_map do |run, index|
          reason = mismatch(ruby.fetch(index), js.fetch(index))
          run.merge(reason: reason, ruby: ruby.fetch(index), js: js.fetch(index)) if reason
        end
        {
          targets: %w[ruby js], reference: "generated", error_modes: error_modes.map(&:to_s),
          compared: runs.length, matched: runs.length - mismatches.length, mismatches: mismatches
        }
      end

      private

      def request_input(input)
        return input unless input.is_a?(String)

        utf8 = input.dup.force_encoding(Encoding::UTF_8)
        utf8.valid_encoding? ? utf8 : { "bytes" => input.bytes }
      end

      def run_ruby(directory, runs)
        path = File.join(directory, "lexer.rb")
        generator = Generator.new(@spec, output: path, options: @options.merge(token_kind: :struct))
        generator.generate
        result_path = File.join(directory, "ruby.json")
        command = [RbConfig.ruby, "-I", File.expand_path("../..", __dir__), "-e", RUBY_RUNNER,
                   path, class_name, result_path]
        _, stderr, status = Open3.capture3(*command, stdin_data: JSON.generate(cases: runs), binmode: true)
        raise CompileError, "JavaScript conformance Ruby worker failed: #{stderr.lines.first&.strip}" unless
          status.success? && File.file?(result_path)

        JSON.parse(File.binread(result_path))
      end

      def run_js(directory, runs, transform)
        path = File.join(directory, "lexer.mjs")
        generator = Generator.new(@spec, options: @options.merge(target: "js"))
        source = generator.generate
        File.binwrite(path, transform ? transform.call(source) : source)
        node = ENV.fetch("NODE", "node")
        begin
          stdout, stderr, status = Open3.capture3(node, RUNNER, path, stdin_data: JSON.generate(cases: runs))
        rescue SystemCallError => e
          raise CompileError, "Node.js is required to verify the JavaScript target (#{node}: #{e.message})"
        end
        raise CompileError, "JavaScript conformance Node worker failed: #{stderr.lines.first&.strip}" unless status.success?

        JSON.parse(stdout)
      end

      def class_name
        @class_name ||= begin
          source = File.binread(@spec).force_encoding(Encoding::UTF_8)
          Source::PrismReader.new(source, path: @spec).read.class_name
        end
      end

      def mismatch(ruby, js)
        ruby_error = ruby.fetch("error")
        js_error = js.fetch("error")
        return "error: ruby #{ruby_error&.fetch('byte_pos').inspect}, js #{js_error&.fetch('byte_pos').inspect}" if ruby_error.nil? != js_error.nil?
        return "error byte: ruby #{ruby_error.fetch('byte_pos')}, js #{js_error.fetch('byte_pos')}" if ruby_error && ruby_error.fetch("byte_pos") != js_error.fetch("byte_pos")

        ruby_tokens = ruby.fetch("tokens")
        js_tokens = js.fetch("tokens")
        ruby_tokens.zip(js_tokens).each_with_index do |(expected, actual), index|
          return "token #{index} missing in js" unless actual

          reason = token_mismatch(expected, actual)
          return "token #{index} #{reason}" if reason
        end
        return "js emitted #{js_tokens.length - ruby_tokens.length} extra tokens" if js_tokens.length > ruby_tokens.length
        return "final state: ruby #{ruby.fetch('state')}, js #{js.fetch('state')}" if ruby.fetch("state") != js.fetch("state")

        nil
      end

      def token_mismatch(expected, actual)
        %w[type start end value text channel leading_trivia].each_with_index do |field, index|
          return "#{field}: ruby #{expected[index].inspect}, js #{actual[index].inspect}" if expected[index] != actual[index]
        end
        nil
      end
    end
  end
end
