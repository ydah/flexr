# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../lib/flexr/lsp/transport"

module FlexrBenchmark
  class LspEdits
    LINE_COUNT = 10_000
    WARMUPS = 10
    SAMPLES = 100
    LIMIT_MS = 16
    SPEC = File.expand_path("../examples/toml/lexer.flexr.rb", __dir__)
    CLI = File.expand_path("../exe/flexr", __dir__)
    URI = "file:///benchmark.toml"
    DOCUMENT = { uri: URI }.freeze

    def run
      Dir.mktmpdir("flexr-lsp-") do |directory|
        map = File.join(directory, "tokens.json")
        File.write(map, JSON.generate(tokens: { NAME: "variable", EQUAL: "operator", BOOLEAN: "keyword", NUMBER: "number" }))
        { ruby: RUBY_DESCRIPTION, lines: LINE_COUNT, fixed_width: measure(map, "+123"), changing_width: measure(map, "+1234") }
      end
    end

    private

    def measure(map, number)
      driver_flags = if defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?
        ["--yjit"]
      elsif defined?(RubyVM::ZJIT) && RubyVM::ZJIT.enabled?
        ["--zjit"]
      else
        ["--disable=yjit,zjit"]
      end
      Open3.popen3({ "RUBYOPT" => nil }, RbConfig.ruby, *driver_flags, CLI, "lsp", "--spec", SPEC, "--token-map", map) do |stdin, stdout, stderr, process|
        @transport = Flexr::LSP::Transport.new(stdout, stdin)
        @id = 0
        legend = request("initialize", capabilities: {}).fetch("capabilities")
                 .fetch("semanticTokensProvider").fetch("legend").fetch("tokenTypes")
        boolean = legend.index("keyword")
        digit = legend.index("number")
        text = "key = true\n" * LINE_COUNT
        notify("textDocument/didOpen", textDocument: DOCUMENT.merge(text: text, version: 1))
        previous = request("textDocument/semanticTokens/full", textDocument: DOCUMENT)
        data = previous.fetch("data")
        expected = data.dup
        raise "unexpected full token count" unless data.size == LINE_COUNT * 15

        numbers = {}
        lines = Random.new(233).then { |random| Array.new(WARMUPS + SAMPLES) { random.rand(LINE_COUNT) } }
        samples = lines.each_with_index.map do |line, index|
          old_value, new_value = numbers[line] ? [number, "true"] : ["true", number]
          numbers[line] = !numbers[line]
          range = { start: { line: line, character: 6 }, end: { line: line, character: 6 + old_value.size } }
          params = { textDocument: DOCUMENT.merge(version: index + 2), contentChanges: [{ range: range, text: new_value }] }
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          notify("textDocument/didChange", **params)
          previous = request("textDocument/semanticTokens/full/delta", textDocument: DOCUMENT, previousResultId: previous.fetch("resultId"))
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
          previous.fetch("edits").reverse_each do |edit|
            data[edit.fetch("start"), edit.fetch("deleteCount")] = edit.fetch("data", [])
          end
          expected[(line * 15) + 12, 2] = [new_value.size, numbers[line] ? digit : boolean]
          raise "incorrect semantic tokens after edit #{index + 1}" unless data == expected

          elapsed * 1000
        end
        request("shutdown")
        notify("exit")
        raise stderr.read unless process.value.success?

        timed = samples.drop(WARMUPS).sort
        p95 = timed[(timed.size * 0.95).ceil - 1]
        middle = timed.size / 2
        { samples: timed.size, median_ms: (timed[middle - 1] + timed[middle]) / 2, p95_ms: p95,
          min_ms: timed.first, max_ms: timed.last, passed: p95 <= LIMIT_MS }
      end
    end

    def request(method, **params)
      @id += 1
      @transport.write(jsonrpc: "2.0", method: method, params: params, id: @id)
      loop do
        response = @transport.read
        raise "LSP process closed its output" if response == :eof
        return response.fetch("result") if response["id"] == @id
      end
    end

    def notify(method, **params)
      @transport.write(jsonrpc: "2.0", method: method, params: params)
    end
  end
end

if $PROGRAM_NAME == __FILE__
  report = FlexrBenchmark::LspEdits.new.run
  puts JSON.pretty_generate(report)
  exit(report.values_at(:fixed_width, :changing_width).all? { |profile| profile.fetch(:passed) } ? 0 : 1)
end
