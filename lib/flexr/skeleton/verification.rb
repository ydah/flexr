# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"

module Flexr
  class Skeleton
    class Verification
      MODES = %i[runtime generated standalone].freeze
      # The native mode loads the generated lexer with the optional
      # flexr-native extension and counts its C scanner calls.
      RUNNER = <<~RUBY
        require "json"
        mode, path, origin, class_name, snapshot_path, result_path = ARGV
        request = JSON.parse(STDIN.binmode.read)
        require "flexr" unless mode == "standalone"
        if mode == "native"
          begin
            require "flexr/native"
          rescue LoadError => error
            abort "flexr-native is not available: \#{error.message}"
          end
          native_calls = 0
          native_trace = TracePoint.new(:c_call) do |event|
            native_calls += 1 if %i[scan materialize].include?(event.method_id) && event.self.is_a?(Flexr::Native::Table)
          end
        end
        if mode == "runtime" && Flexr::Source.rule_file?(origin)
          eval(Flexr::Source.ruby_source(origin), TOPLEVEL_BINDING, origin, 1)
        elsif mode == "runtime"
          load origin
        else
          eval(File.read(path, encoding: "UTF-8"), TOPLEVEL_BINDING, origin, 1)
        end
        if request["compare_native"] && mode != "native" && defined?(Flexr::Native)
          Flexr.native = false
        end
        require snapshot_path
        snapshot = Flexr::Testing::Snapshot
        name = class_name.delete_prefix("::")
        klass = Flexr::Lexer.subclasses.find { |lexer| lexer.name == name } or abort "missing lexer: \#{name}"
        # Only this subprocess must exercise the native scan_one hook on each pull.
        if mode == "native" && klass.private_method_defined?(:__flexr_generated_next_token)
          klass.undef_method(:__flexr_generated_next_token)
        end
        config = klass.__flexr_config
        if mode == "runtime"
          request.fetch("runtime_options").each { |method, value| klass.public_send(method, value.to_sym) }
          limit = request["max_dfa_states"]
          config.options[:max_dfa_states] = limit if limit
        end
        calls = []
        outcomes = request.fetch("cases").map do |item|
          before = native_calls
          value = item.fetch("input")
          input = value.is_a?(String) ? value : value.fetch("bytes").pack("C*")
          lexer = klass.new(input.force_encoding(config.encoding), filename: origin)
          lexer.begin_state(item.fetch("state").to_sym)
          expect = item["expect"]&.map do |kind|
            (kind.is_a?(String) ? kind : kind.fetch("bytes").pack("C*").force_encoding(kind.fetch("encoding"))).to_sym
          end
          arguments = if expect.nil?
            {}
          elsif mode == "runtime"
            { expect: expect }
          else
            { parser_state: item.fetch("parser_state") }
          end
          tokens = []
          error = begin
            native_trace&.enable
            while (token = lexer.next_token(**arguments))
              tokens << token
            end
            nil
          rescue StandardError => caught
            report = { class: caught.class.name, message: snapshot.encode(caught.message) }
            %i[filename byte_pos line text rule].each do |field|
              report[field] = snapshot.encode(caught.public_send(field)) if caught.respond_to?(field)
            end
            report[:code] = caught.diagnostic&.code if caught.respond_to?(:diagnostic)
            report
          ensure
            native_trace&.disable
          end
          calls << native_calls - before if native_trace
          { tokens: snapshot.encode(tokens), state: lexer.state, byte_pos: lexer.byte_pos, error: error }
        end
        File.binwrite(result_path, JSON.generate(native_trace ? { outcomes: outcomes, native_calls: calls } : outcomes))
      RUBY

      def initialize(spec, class_name:, options:, modes: MODES)
        @spec = File.expand_path(spec)
        @class_name = class_name
        @options = options
        @modes = modes
      end

      # contexts: [{parser_state:, expect:}] repeats each case with the
      # generated parser_state: masks against runtime expect: filtering.
      def compare(cases, contexts: nil)
        runs = cases.map { |item| item.slice(:state, :input) }
        if contexts
          runs = runs.product(contexts).map do |item, context|
            item.merge(parser_state: context.fetch(:parser_state), expect: context.fetch(:expect).map { |kind| encode_kind(kind) })
          end
        end
        outcomes = Dir.mktmpdir("flexr-skeleton-verify-") do |directory|
          request = {
            cases: runs,
            compare_native: @modes.include?(:native),
            runtime_options: @options.slice(:backend, :token_kind, :accel),
            max_dfa_states: @options[:max_dfa_states]
          }
          @modes.to_h { |mode| [mode, run_mode(mode, directory, request)] }
        end
        native = outcomes[:native]&.fetch("native_calls")
        outcomes[:native] = outcomes[:native].fetch("outcomes") if native
        mismatches = runs.each_with_index.filter_map do |item, index|
          results = outcomes.transform_values { |entries| entries.fetch(index) }
          next if results.values.uniq.one?

          item.merge(outcomes: results)
        end
        result = { modes: @modes, compared: runs.size, matched: runs.size - mismatches.size, mismatches: mismatches }
        result[:parser_states] = contexts.map { |context| context.fetch(:parser_state) } if contexts
        if native
          scanned = native.count(&:positive?)
          result[:native] = { scanned: scanned, fallback: runs.size - scanned, calls: native.sum }
        end
        result
      end

      private

      def encode_kind(kind)
        name = kind.to_s
        name.ascii_only? ? name : { bytes: name.bytes, encoding: name.encoding.name }
      end

      def run_mode(mode, directory, request)
        source_path = @spec
        if mode != :runtime
          source_path = File.join(directory, "#{mode}.rb")
          options = @options.merge(standalone: mode == :standalone)
          Generator.new(@spec, output: source_path, options: options).generate
        end
        result_path = File.join(directory, "#{mode}.json")
        snapshot_path = File.expand_path("../testing.rb", __dir__)
        command = [RbConfig.ruby]
        command.push("-I", File.expand_path("../..", __dir__)) unless mode == :standalone
        command.push("-e", RUNNER, mode.to_s, source_path, @spec, @class_name, snapshot_path, result_path)
        _, stderr, status = Open3.capture3(*command, stdin_data: JSON.generate(request), binmode: true)
        unless status.success? && File.file?(result_path)
          detail = stderr.lines.first&.strip
          detail = "worker exited without producing a report (#{status})" if detail.nil? || detail.empty?
          raise CompileError, "skeleton #{mode} verification failed: #{detail}"
        end

        JSON.parse(File.binread(result_path))
      end
    end
  end
end
