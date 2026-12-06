# frozen_string_literal: true

require_relative "matrix"

module Flexr
  module Benchmarking
    class WorkloadBaseline < Runner
      PAIRS = 5
      SCANS = 3
      CHILD_ENV = { "RUBYOPT" => nil, "RUBYLIB" => nil }.freeze
      LOAD_PROBE = <<~'RUBY'
        target = ARGV.fetch(0)
        before = $LOADED_FEATURES.dup
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        loaded = require(target)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        features = $LOADED_FEATURES - before
        abort "require did not load #{target}" unless loaded && !features.empty?
        if target == "flexr/runtime"
          abort "runtime did not load" unless defined?(Flexr::Lexer)
        else
          tokens = JsonExample::Lexer.new('{"answer": 42}').tokens
          expected = [[:LBRACE, "{"], [:STRING, "answer"], [:COLON, ":"], [:NUMBER, 42.0], [:RBRACE, "}"]]
          abort "generated JSON tokens differ" unless tokens == expected
        end
        require "json"
        puts JSON.generate(elapsed: elapsed, features: features)
      RUBY

      def self.run
        root = RubyMatrix::ROOT
        engines = RubyMatrix::FLAGS.keys.to_h do |engine|
          probe = child(engine, "-e", RubyMatrix::PROBE, engine)
          raise "#{engine} unavailable: #{probe.fetch('reason')}" unless probe.fetch("available")

          [engine, probe.fetch("ruby")]
        end
        cells = RubyMatrix::WORKLOADS.product(INPUT_MODES, engines.keys)
        verified = cells.to_h do |workload, input_mode, engine|
          spec = File.join(root, "examples", workload, "lexer.flexr.rb")
          args = ["--spec", spec, "--input-mode", input_mode]
          [[workload, input_mode, engine], [args, child(engine, __FILE__, "verify", *args)]]
        end
        warn "verified token parity for #{verified.size} workload cells"
        workloads = verified.map do |(workload, input_mode, engine), (args, parity)|
          scanners = %w[runtime generated]
          scanners << "handwritten" if workload == "json"
          samples = paired(scanners) do |scanner|
            child(engine, __FILE__, "sample", scanner, parity.fetch("tokens").to_s, *args)
          end
          warn "measured #{workload}/#{input_mode}/#{engine}"
          { workload: workload, input_mode: input_mode, engine: engine, parity: parity, samples: samples }
        end
        loads = Dir.mktmpdir("flexr-cold-load-") do |directory|
          artifact = File.join(directory, "json_lexer.rb")
          File.write(artifact, Flexr::Generator.new(DEFAULT_SPEC).generate)
          engines.keys.to_h do |engine|
            samples = paired(["flexr/runtime", artifact]) { |target| child(engine, "-e", LOAD_PROBE, target) }
            [engine, { bytes: File.size(artifact), sha256: Digest::SHA256.file(artifact).hexdigest,
                       samples: samples.map { |pair| pair.transform_keys { |key| key == artifact ? "generated_json" : key } } }]
          end
        end
        { engines: engines, workloads: workloads, cold_loads: loads }
      end

      def self.paired(sides)
        Array.new(PAIRS) do |index|
          order = index.even? ? sides : sides.reverse
          order.to_h { |side| [side, yield(side)] }
        end
      end

      def self.child(engine, *arguments)
        stdout, stderr, status = Open3.capture3(CHILD_ENV, RbConfig.ruby, *RubyMatrix::FLAGS.fetch(engine),
                                                "-Ilib", *arguments, chdir: RubyMatrix::ROOT)
        raise "#{engine} #{arguments.first(3).join(' ')} failed: #{stderr}#{stdout}" unless status.success?

        JSON.parse(stdout)
      end

      def verify
        source = File.expand_path(@options.fetch(:spec))
        input = input_for(source)
        runtime = load_runtime(source)
        expected = token_digest(runtime, input)
        if source.match?(%r{/examples/json/}) &&
           runtime.new(input).tokens != FlexrBenchmark::JsonHandwrittenLexer.new(input).tokens
          raise "handwritten token parity failed for #{source}"
        end
        generated = load_generated(source)
        verify_parity(source, generated, input, expected)
        { tokens: runtime.new(input).tokens.size, input_bytes: input.bytesize,
          input_sha256: Digest::SHA256.hexdigest(input), source_sha256: Digest::SHA256.file(source).hexdigest }
      end

      def sample(scanner, expected)
        source = File.expand_path(@options.fetch(:spec))
        input = input_for(source)
        lexer = case scanner
        when "runtime" then load_runtime(source)
        when "generated"
          load_runtime(source)
          load_generated(source)
        when "handwritten" then FlexrBenchmark::JsonHandwrittenLexer
        else raise ArgumentError, "unknown scanner: #{scanner}"
        end
        SCANS.times { lexer.new(input).tokens }
        scans = Array.new(SCANS) do
          GC.start
          before = GC.stat(:total_allocated_objects)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          tokens = lexer.new(input).tokens
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
          allocated = GC.stat(:total_allocated_objects) - before
          raise "expected #{expected} tokens, got #{tokens.size}" unless tokens.size == expected

          { tokens: tokens.size, elapsed: elapsed, allocations: allocated }
        end
        { scans: scans }
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  command = ARGV.shift
  benchmark = Flexr::Benchmarking::WorkloadBaseline
  result = case command
  when nil then benchmark.run
  when "verify" then benchmark.new(Flexr::Benchmarking.parse(ARGV)).verify
  when "sample"
    scanner, expected = ARGV.shift(2)
    benchmark.new(Flexr::Benchmarking.parse(ARGV)).sample(scanner, Integer(expected, 10))
  else abort "unknown command: #{command}"
  end
  puts JSON.pretty_generate(result)
end
