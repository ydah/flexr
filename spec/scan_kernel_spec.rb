# frozen_string_literal: true

require "flexr/skeleton"
require "json"
require "open3"
require "rbconfig"
require_relative "support/reference_scanners"

RSpec.describe "single scan kernel" do
  kernel_path = File.expand_path("../lib/flexr/runtime/scan_kernel.rb", __dir__)
  examples = Dir[File.expand_path("../examples/*/lexer.flexr", __dir__)] +
             [File.expand_path("../lib/flexr/regexp/tokenizer.flexr", __dir__)]
  # A step guard sends runtime and generated lexers through the conditions scanner.
  guarded = { max_steps: 1 << 40 }.freeze

  # Each lexer covers one group of scanner features. Inputs mix the alphabet of its rules.
  context_inputs = ["#dir if x = 12", "else iff\n#x aab ab b", "ab=3\nzz", "aaaa", "x  =1 a\n", "#\n#a=", "é if",
                    "12px 3 @user a@b", "end ends\nend", "@@x 9px@"]
  feature_lexers = {
    "context" => [<<~'RUBY', context_inputs],
      %%
      ^#[a-z]+  emit :DIRECTIVE
      [a-z]+/\s*=  emit :NAME
      [a-z]+$  emit :TAIL
      if|else  [priority: 1] emit :KEYWORD
      \bend\b  emit :END
      (?<=@)[a-z]+  emit :HANDLE
      [a-z]+  emit :IDENT
      a*b  emit :AB
      [0-9]+(?=px)  emit :LENGTH
      [0-9]+  emit :INT, Integer(text)
      [=#@]  emit :PUNCT
      \s+  skip
      %%
      class KernelContextLexer < Flexr::Lexer
      end
    RUBY
    "captures" => [<<~'RUBY', ["key:12 f(x) g (y)", "a:1b:22", "name(", "ab:", "x:9:9", "é:1"]],
      %%
      (?<key>[a-z]+):(?<value>[0-9]+)  emit :PAIR, [captures[:key], captures[:value]]
      (?<name>[a-z]+)\((?<arg>[a-z]*)  emit :CALL, [captures[:name], captures[:arg]]
      (?<word>[a-z]+)/[ ]*\(  emit :FUNC, captures[:word]
      [a-z]+  emit :WORD
      [0-9]+  emit :NUM
      [:(),]  emit :PUNCT
      \s+  skip
      %%
      class KernelCaptureLexer < Flexr::Lexer
      end
    RUBY
    "shortest" => [<<~'RUBY', ['say "hi there!" ok', '"abc!"', '"" x', '"a!b"c', '"é!"']],
      %x raw
      %shortest raw
      %%
      \"  emit :OPEN; push(:raw)
      <raw>[a-z]+/!  emit :BANG
      <raw>[^"]+  emit :TEXT
      <raw>\"  emit :CLOSE; pop
      [a-z]+  emit :WORD
      [!]     emit :PUNCT
      \s+     skip
      %%
      class KernelShortestLexer < Flexr::Lexer
      end
    RUBY
    "firstmatch" => [<<~'RUBY', ["if iffy 12; 3 x", "12", "ifif;", "a1 2;;"]],
      %backend firstmatch
      %%
      if  emit :IF
      [a-z]+  emit :IDENT
      [0-9]+/;  emit :STATEMENT
      [0-9]+  emit :NUM
      [;]  emit :SEMI
      \s+  skip
      %%
      class KernelFirstmatchLexer < Flexr::Lexer
      end
    RUBY
    "utf8" => [<<~'RUBY', ["héllo wörld", "あいう えお", "a😀b c", "ééé ", "ab cd"]]
      %%
      \p{L}+  emit :WORD
      [^\p{L}\s]+  emit :OTHER
      \s+  skip
      %%
      class KernelUtf8Lexer < Flexr::Lexer
      end
    RUBY
  }.freeze

  def load_lexer(source)
    source = Flexr::Source.ruby_source("test.flexr", source) if source.match?(/^%%$/)
    # The regexp tokenizer opens `module Flexr`; keep its references on the real library.
    source = source.sub(/^require "flexr"\n/, "").gsub(/(?<![:\w])Flexr::/, "::Flexr::")
    namespace = Flexr::Source.load_ruby(source)
    lexer = nil
    queue = [namespace]
    until queue.empty? || lexer
      scope = queue.shift
      scope.constants(false).each do |name|
        value = scope.const_get(name, false)
        lexer = value if value.is_a?(Class) && value < Flexr::Lexer
        queue << value if value.is_a?(Module) && !value.is_a?(Class)
      end
    end
    lexer || raise("no lexer in source")
  end

  def observe
    [:tokens, yield]
  rescue Flexr::LexError => e
    [:error, e.class, e.message]
  end

  def outcome(lexer, input, **) = observe { lexer.new(input, **).tokens }

  def reference(lexer, input, **) = observe { ReferenceScanners.lexer(lexer, input, **).tokens }

  # Parser expectations send every token through the conditions scanner.
  def expecting(scanner, types)
    observe do
      tokens = []
      while (token = scanner.next_token(expect: types))
        tokens << token
      end
      tokens
    end
  end

  def pushed(lexer, input, size)
    observe do
      stream = lexer.push
      input.b.bytes.each_slice(size).flat_map { |bytes| stream.feed(bytes.pack("C*")) } + stream.finish
    end
  end

  def skeleton_inputs(path, options = {})
    parsed = Flexr::Source.read(path)
    compiled = Flexr::CLI.compile(parsed, overrides: options)
    report = Flexr::Skeleton.new(compiled, encoding: parsed.config.fetch(:encoding)).report
    inputs = report.fetch(:cases).select { |entry| entry.fetch(:state) == :initial }.map { |entry| entry.fetch(:input) }
    inputs.map { |input| input.dup.force_encoding(parsed.config.fetch(:encoding)) }
  end

  def kernel_calls(path, &)
    calls = Hash.new(0)
    trace = TracePoint.new(:call) { |point| calls[point.method_id] += 1 if point.path == path }
    trace.enable(&)
    calls
  end

  def generated_lexer(directory, source, **options)
    spec = File.join(directory, "lexer-#{options.hash.abs}.flexr")
    File.write(spec, source)
    load_lexer(Flexr::Generator.new(spec, options: options).generate)
  end

  # Every mode against the reference loops: plain, frozen, guarded, and limited
  # input; push input split inside UTF-8 scalars; and incremental relexing.
  def expect_parity(lexers, input, oracle, firstmatch: false)
    expected = reference(oracle, input.dup)
    lexers.each do |name, lexer|
      [input.dup, input.dup.freeze].each do |string|
        expect(outcome(lexer, string)).to eq(expected), "#{name} #{string.inspect}"
      end
      expect(outcome(lexer, input.dup, max_steps: 1 << 40)).to eq(expected), "#{name} guarded #{input.inspect}"
      limited = { max_token_size: 3 }
      expect(outcome(lexer, input.dup, **limited)).to eq(reference(oracle, input.dup, **limited)), "#{name} limit #{input.inspect}"
      expect(observe { lexer.new(input.dup, max_steps: 1 << 40).tap(&:tokens).steps })
        .to eq(observe { ReferenceScanners.lexer(oracle, input.dup, max_steps: 1 << 40).tap(&:tokens).steps }), "#{name} steps"
      [1, 3].each { |size| expect(pushed(lexer, input, size)).to eq(expected), "#{name} push #{size} #{input.inspect}" }
      types = expected.first == :tokens ? expected.last.map(&:first).uniq : []
      [types, types.first(1)].each do |subset|
        expect(expecting(lexer.new(input.dup), subset))
          .to eq(expecting(ReferenceScanners.lexer(oracle, input.dup), subset)), "#{name} expect #{subset} #{input.inspect}"
      end
      next if firstmatch || expected.first == :error

      document = lexer.incremental(input.dup)
      expect([:tokens, document.tokens]).to eq(expected), "#{name} incremental #{input.inspect}"
      edited = "#{input} #{input}"
      edit = Flexr::Runtime::Edit.new(start_byte: input.bytesize, end_byte: input.bytesize, replacement: " #{input}")
      revised = observe { document.relex(edit).tokens }
      expect(revised).to eq(reference(oracle, edited)), "#{name} relex #{edited.inspect}"
    end
  end

  it "defines every runtime scan loop from the kernel source" do
    owners = {
      Flexr::Runtime::Interpreter => %i[scan_fixed_source scan_with_conditions consider_acceptances trailing_length],
      Flexr::Recognizer => %i[walk],
      Flexr::Runtime::ShortestMatch => %i[scan_shortest shortest_trailing_length],
      Flexr::Runtime::TaggedTrailing => %i[scan_tagged_trailing],
      Flexr::Runtime::LastAcceptance => %i[scan_last_acceptance],
      Flexr::Runtime::BackupScanning => %i[__flexr_backup_suffix],
      Flexr::Runtime::Firstmatch => %i[scan_firstmatch]
    }
    owners.each do |owner, names|
      names.each do |name|
        expect(owner.instance_method(name).source_location.first).to eq(kernel_path), "#{owner}##{name}"
      end
    end
    %w[interpreter recognizer shortest_match tagged_trailing last_acceptance backup_memo].each do |file|
      source = File.read(File.expand_path("../lib/flexr/runtime/#{file}.rb", __dir__))
      expect(source).not_to match(/cursor \+= 1|getbyte\(cursor\)/), file
    end
  end

  it "emits the generated scan loops and selection from the same kernel source" do
    path = examples.find { |example| example.end_with?("/json/lexer.flexr") }
    kernel = Flexr::Runtime::ScanKernel
    {
      { backend: :table } => %i[rows dfa],
      { backend: :direct } => %i[direct direct_value],
      { backend: :table, table_format: :packed } => %i[rows dfa]
    }.each do |options, (layout, buffer_layout)|
      generated = Flexr::Generator.new(path, options: options).generate
      fixed = kernel.loop_source(layout: layout, winners: layout != :dfa, indent: "")
      lines = generated.lines.drop_while { |line| !line.include?("def __flexr_generated_scan_simple(") }
      lines = lines.drop_while { |line| line.strip != "while (byte = source.getbyte(cursor))" }
      expect(lines).not_to be_empty, options.inspect
      indent = lines.first[/\A */]
      finish = lines.index("#{indent}return best\n")
      expect(finish).not_to be_nil, options.inspect
      body = lines.take(finish + 1)
      expect(body.map { |line| line.delete_prefix(indent) }).to eq(fixed.map { |line| "#{line}\n" }), options.inspect

      selection = kernel.selection(
        accepts: "dfa.accepts[state]", rules: "self.class.__flexr_rules", match: "@__flexr_generated_match",
        start: "start_position", conditions: ["if acceptance.end_anchor && !(buffer.eof?(cursor) || buffer.getbyte(cursor) == 0x0a)"],
        tie: "rule.index > best.rule.index"
      )
      stripped = generated.lines.map(&:strip).join("\n")
      expect(stripped).to include(selection.map(&:strip).join("\n")), options.inspect
      expect(stripped.scan(kernel.transition(buffer_layout).join("\n")).length).to be >= 2, options.inspect
    end
  end

  it "embeds only literal integers, fixed names, and inspected symbols" do
    sources = %i[interpreter recognizer shortest tagged_trailing backup firstmatch].map { |target| Flexr::Runtime::ScanKernel.source_for(target) }
    sources.each do |source|
      expect(source.scan(/"[^"]*"|'[^']*'/)).to be_empty
      expect { RubyVM::InstructionSequence.compile(source) }.not_to raise_error
    end
  end

  examples.each do |path|
    name = File.basename(File.dirname(path))
    name = "regexp tokenizer" if name == "regexp"

    %i[table direct].each do |backend|
      it "matches the reference scanners for #{name} skeleton inputs with the #{backend} backend" do
        source = File.read(path).gsub(/^%backend \w+\n/, "")
        source = "%backend #{backend}\n#{source}"
        runtime = load_lexer(source)
        Dir.mktmpdir("flexr-scan-kernel-") do |directory|
          spec = File.join(directory, "lexer.flexr")
          File.write(spec, source)
          generated = load_lexer(Flexr::Generator.new(spec).generate)
          inputs = skeleton_inputs(spec) + [File.read(spec)]

          calls = kernel_calls(kernel_path) do
            inputs.each do |input|
              expected = reference(runtime, input.dup)
              expect(reference(runtime, input.dup, **guarded)).to eq(expected), "reference guarded #{input.inspect}"
              [runtime, generated].each do |lexer|
                [input.dup, input.dup.freeze].each do |string|
                  expect(outcome(lexer, string)).to eq(expected), "#{lexer} #{string.inspect}"
                end
                expect(outcome(lexer, input.dup, **guarded)).to eq(expected), "#{lexer} guarded #{input.inspect}"
              end
            end
          end
          expect(calls.keys).to include(:scan_fixed_source, :scan_with_conditions)
        end
      end
    end
  end

  feature_lexers.each do |name, (source, inputs)|
    it "matches the reference scanners for #{name} rules in runtime, generated, push, and incremental modes" do
      runtime = load_lexer(source)
      Dir.mktmpdir("flexr-scan-kernel-") do |directory|
        lexers = { runtime: runtime }
        backends = name == "firstmatch" ? [{}] : [{ backend: :table }, { backend: :direct }]
        backends.each { |options| lexers["generated #{options}"] = generated_lexer(directory, source, **options) }
        random = Random.new(name.sum)
        alphabet = inputs.join.chars.uniq
        cases = inputs + Array.new(24) { Array.new(random.rand(1..12)) { alphabet.sample(random: random) }.join }

        calls = kernel_calls(kernel_path) do
          cases.each { |input| expect_parity(lexers, input, runtime, firstmatch: name == "firstmatch") }
        end
        expect(calls).not_to be_empty
      end
    end

    it "matches the reference scanners for #{name} rules in standalone lexers" do
      runtime = load_lexer(source)
      cases = inputs.map { |input| [input, reference(runtime, input.dup)] }
      Dir.mktmpdir("flexr-scan-kernel-") do |directory|
        spec = File.join(directory, "lexer.flexr")
        File.write(spec, source)
        (name == "firstmatch" ? %i[firstmatch] : %i[table direct]).each do |backend|
          output = File.join(directory, "lexer.#{backend}.rb")
          generated = Flexr::Generator.new(spec, output: output, options: { standalone: true, backend: backend }).generate
          expect(generated).not_to include("module ScanKernel")
          File.write(output, generated)
          script = <<~RUBY
            require "json"
            load ARGV.fetch(0)
            klass = ObjectSpace.each_object(Class).find { |c| c < Flexr::Lexer && c.name&.start_with?("Kernel") }
            JSON.parse(STDIN.read).each do |input|
              outcome = begin
                [:tokens, klass.new(input).tokens]
              rescue Flexr::LexError => e
                [:error, e.class.name, e.message]
              end
              puts outcome.inspect
            end
          RUBY
          stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-e", script, output, stdin_data: JSON.generate(cases.map(&:first)))
          expect(status).to be_success, stderr
          actual = stdout.force_encoding(Encoding::UTF_8).lines(chomp: true)
          cases.each_with_index do |(input, expected), index|
            expected = [expected[0], expected[1].name, expected[2]] if expected.first == :error
            expect(actual.fetch(index)).to eq(expected.inspect), "#{backend} #{input.inspect}"
          end
        end
      end
    end
  end

  it "matches the reference recognizer at every offset" do
    feature_lexers.except("firstmatch").each do |name, (source, inputs)|
      lexer = load_lexer(source)
      states = lexer.__flexr_states.keys
      states.each do |state|
        recognizer = lexer.recognizer(state: state)
        oracle = ReferenceScanners.recognizer(lexer, state: state)
        inputs.each do |input|
          (0..input.bytesize).each do |offset|
            expect(recognizer.match(input, offset)).to eq(oracle.match(input, offset)), "#{name} #{state} #{input.inspect}@#{offset}"
          end
        end
      end
    end
  end

  it "embeds the kernel's scanner source for each standalone owner" do
    source = <<~RUBY
      %%
      a  emit :A
      a*b  emit :AB
      %%
      class StandaloneKernelLexer < Flexr::Lexer
      end
    RUBY
    Dir.mktmpdir("flexr-scan-kernel-") do |directory|
      spec = File.join(directory, "lexer.flexr")
      File.write(spec, source)
      { table: :rows, direct: :direct }.each do |backend, layout|
        output = File.join(directory, "lexer.#{backend}.rb")
        generated = Flexr::Generator.new(spec, output: output, options: { standalone: true, backend: backend }).generate

        expect(generated).not_to include("module ScanKernel")
        expect(generated.scan("def scan_fixed_source").length).to eq(1)
        expect(generated).to include(Flexr::Runtime::ScanKernel.standalone_source(%i[interpreter recognizer backup], layouts: [layout]))
        expect(generated).not_to include("def scan_shortest", "def scan_tagged_trailing")
        expect(generated).not_to include(layout == :direct ? "transitions = dfa.transitions" : "direct_nxt = direct.fetch")
        script = "load ARGV.fetch(0); p StandaloneKernelLexer.new(ARGV.fetch(1)).tokens.map(&:first)"
        stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-e", script, output, "aaab#{'a' * 40}")
        expect(status).to be_success, stderr
        expect(stdout).to eq("#{([:AB] + ([:A] * 40)).inspect}\n")
      end
    end
  end

  it "backs up through memoized suffixes identically in runtime and generated kernels" do
    source = <<~RUBY
      %%
      a  emit :A
      a*b  emit :AB
      \\s+  skip
      %%
      class BackupKernelLexer < Flexr::Lexer
      end
    RUBY
    runtime = load_lexer(source)
    Dir.mktmpdir("flexr-scan-kernel-") do |directory|
      generated = generated_lexer(directory, source)
      direct = generated_lexer(directory, source, backend: :direct)
      input = "#{'a' * 64} #{'a' * 63}b a"
      expected = reference(runtime, input)

      expect(expected.last.map(&:first).tally).to eq(A: 65, AB: 1)
      [runtime, generated, direct].each do |lexer|
        expect(outcome(lexer, input)).to eq(expected)
        expect(outcome(lexer, input.dup.freeze)).to eq(expected)
        expect(pushed(lexer, input, 7)).to eq(expected)
      end
    end
  end

  describe "runtime specialization" do
    it "runs scanner hooks prepended to the interpreter after compilation" do
      script = <<~RUBY
        require "flexr"
        lexer = Class.new(Flexr::Lexer) { rule(/[a-z]+/, emit: :WORD) }
        input = "word".freeze
        expected = [[:WORD, input]]
        abort "wrong initial tokens" unless lexer.new(input).tokens == expected
        observed = []
        hook = Module.new do
          define_method(:scan_fixed_source) do |machine, position, source|
            observed << position
            super(machine, position, source)
          end
          private :scan_fixed_source
        end
        Flexr::Runtime::Interpreter.prepend(hook)
        abort "wrong hooked tokens" unless lexer.new(input).tokens == expected
        abort "scanner hook was bypassed" if observed.empty?
      RUBY
      lib = File.expand_path("../lib", __dir__)
      _, stderr, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
      expect(status).to be_success, stderr
    end

    def interpreter_of(scanner)
      scanner.next_token
      scanner.instance_variable_get(:@interpreter)
    end

    it "skips unused matching policies on plain input but still filters parser expectations" do
      lexer = Class.new(Flexr::Lexer) do
        rule("if", emit: :IF)
        rule(/[a-z]+/, emit: :WORD)
      end
      scanner = lexer.new("ifif")
      calls = []
      trace = TracePoint.new(:call) { |event| calls << event.defined_class if event.method_id == :scan }
      expect(trace.enable { scanner.next_token }).to eq([:WORD, "ifif"])
      expect(calls).not_to include(Flexr::Runtime::ShortestMatch, Flexr::Runtime::TaggedTrailing)
      expect(lexer.new("if").next_token(expect: [:WORD])).to eq([:WORD, "if"])
    end

    it "generates each runtime lexer's scanners for its own table layouts" do
      words = Class.new(Flexr::Lexer) do
        rule(/[a-z]+/, emit: :WORD)
        rule(/ /, skip: true)
      end
      numbers = Class.new(Flexr::Lexer) { rule(/[0-9]+/, emit: :NUM) }
      specialized = interpreter_of(words.new("ab cd")).class

      expect(specialized.superclass).to equal(Flexr::Runtime::Interpreter)
      expect(specialized.name).to eq("Flexr::Runtime::Interpreter(anonymous lexer: lazy)")
      expect(interpreter_of(words.new("x")).class).to equal(specialized)
      expect(interpreter_of(numbers.new("1")).class).not_to equal(specialized)
      %i[scan_fixed_source scan_with_conditions consider_acceptances trailing_length].each do |name|
        method = specialized.instance_method(name)
        expect([method.owner, method.source_location.first]).to eq([specialized, kernel_path]), name.to_s
      end
      expect(Flexr::Runtime::ScanKernel.source_for(:interpreter, layouts: [:lazy])).not_to include("dfa.direct")
      expect(words.new("ab cd").tokens).to eq([[:WORD, "ab"], [:WORD, "cd"]])
    end

    it "generates scanners again when compile! replaces the lazy tables" do
      # Runtime compilation leaves direct tables to generated artifacts.
      { table: ": rows)", direct: ": rows)" }.each do |backend, suffix|
        lexer = Class.new(Flexr::Lexer) do
          backend backend
          rule(/[a-z]+/, emit: :WORD)
        end
        lazy = interpreter_of(lexer.new("ab")).class
        lexer.compile!
        eager = interpreter_of(lexer.new("ab")).class

        expect(lazy.name).to end_with(": lazy)")
        expect(eager.name).to end_with(suffix)
        expect(lexer.new("ab").tokens).to eq([[:WORD, "ab"]])
      end
    end

    it "scans after an eagerly compiled lexer class is frozen" do
      lexer = Class.new(Flexr::Lexer) { rule("a", emit: :A) }
      lexer.compile!
      lexer.freeze

      expect(lexer.new("a").tokens).to eq([[:A, "a"]])
    end

    it "keeps the general scanners for generated lexers and interpreter subclasses" do
      path = examples.find { |example| example.end_with?("/json/lexer.flexr") }
      generated = load_lexer(Flexr::Generator.new(path).generate)
      scanner = generated.new("[1]")
      scanner.next_token(expect: %i[LBRACKET])
      runtime = Class.new(Flexr::Lexer) { rule(/[a-z]+/, emit: :WORD) }

      expect(scanner.instance_variable_get(:@interpreter).class).to equal(Flexr::Runtime::Interpreter)
      expect(ReferenceScanners::Interpreter.new(runtime.new("a")).class).to equal(ReferenceScanners::Interpreter)
    end
  end

  describe "runtime action methods" do
    def action(index) = :"__flexr_action_#{index}"

    it "binds runtime actions without evaluating a dispatcher string" do
      lexer = Class.new(Flexr::Lexer) do
        rule("a") { emit :A, text }
        rule("b") { |value| emit :B, value }
      end
      trace = TracePoint.new(:c_call) do |event|
        raise "dispatcher evaluated Ruby" if event.method_id == :module_eval && event.path.end_with?("/action_methods.rb")
      end
      expect(trace.enable { lexer.new("ab").tokens }).to eq([[:A, "a"], [:B, nil]])
    end

    it "calls parameterless Proc actions as methods with their closures" do
      counter = 0
      lexer = Class.new(Flexr::Lexer) do
        rule(/a/) { emit :A, counter += 1 }
        rule(/b/) { emit :B, self.class.name }
        rule(/ /, skip: true)
      end

      expect(lexer.new("a b a").tokens).to eq([[:A, 1], [:B, nil], [:A, 2]])
      expect(counter).to eq(2)
      expect(lexer.private_method_defined?(action(0))).to be(true)
      expect(lexer.private_instance_methods(false)).to be_empty
      expect(lexer.ancestors[1].name).to start_with("Flexr::Runtime::ActionMethods(")
    end

    it "keeps instance_exec for actions whose behavior a method would change" do
      lexer = Class.new(Flexr::Lexer) do
        rule(/a/) { |value| emit :ARITY, value }
        rule(/b/) { emit :METHOD, __method__ }
        rule(/c/) { return }
        rule(/d/) { %w[x y].each { |item| break item if item == "x" } && emit(:BREAK, text) }
        rule(/e/) { emit :E, text }
        rule(/f/) { emit :CALLEE, __callee__ }
        rule(/g/) { emit :EVAL, eval("__method__", nil, __FILE__, __LINE__) }
        rule(/h/) { emit :DISPATCH, send(:__callee__) }
      end

      expect(lexer.new("abdfgh").tokens).to eq([[:ARITY, nil], [:METHOD, nil], [:BREAK, "d"], [:CALLEE, nil], [:EVAL, nil], [:DISPATCH, nil]])
      expect { lexer.new("c").tokens }.to raise_error(LocalJumpError)
      expect((0..3).map { |index| lexer.private_method_defined?(action(index)) }).to all(be(false))
      expect(lexer.private_method_defined?(action(4))).to be(true)
    end

    it "runs method actions through prepended execute hooks and traces" do
      lexer = Class.new(Flexr::Lexer) do
        rule(/[a-z]+/) { emit :WORD, text.upcase }
        rule(/ /, skip: true)
      end
      seen = []
      hook = Module.new do
        define_method(:execute) do |rule|
          seen << rule.index
          super(rule)
        end
        private :execute
      end
      scanner = lexer.new("ab cd")
      scanner.singleton_class.prepend(hook)

      expect(scanner.tokens).to eq([[:WORD, "AB"], [:WORD, "CD"]])
      expect(seen).to eq([0, 1, 0])
      trace = Flexr::Trace.new(lexer.new("ab"))
      expect(trace.run).to eq([[:WORD, "AB"]])
      expect(trace.steps.length).to eq(1)
    end

    it "dispatches each subclass's actions by its own rule indexes" do
      parent = Class.new(Flexr::Lexer) do
        rule(/a/) { emit :PARENT_A }
        rule(/ /, skip: true)
      end
      child = Class.new(parent) do
        rule(/a/) { |unused| emit :CHILD_A, unused }
        rule(/ /, skip: true)
      end

      expect(parent.new("a a").tokens).to eq([[:PARENT_A, "a"], [:PARENT_A, "a"]])
      expect(child.new("a a").tokens).to eq([[:CHILD_A, nil], [:CHILD_A, nil]])
      expect(child.ancestors[1].private_method_defined?(action(0), false)).to be(false)
      expect(parent.ancestors[1].private_method_defined?(action(0), false)).to be(true)
    end

    describe "instance_exec overrides" do
      define_method(:word_lexer) do |base = Flexr::Lexer, &body|
        Class.new(base) do
          class_eval(&body) if body
          rule(/[a-z]+/) { emit :WORD, text }
          rule(/[0-9]+/) { emit :NUMBER, text.to_i }
          rule(/ /) { nil }
        end
      end

      def recorder(log)
        Module.new do
          define_method(:instance_exec) do |*args, &block|
            log << block
            super(*args, &block)
          end
        end
      end

      # The Proc actions that the 2.3 runtime passed to instance_exec, in order.
      def old_calls(lexer, input)
        actions = lexer.__flexr_rules.map(&:action)
        input.scan(/[a-z]+|[0-9]+| /).map { |token| actions[[/[a-z]/, /[0-9]/, / /].index { |kind| token.match?(kind) }] }
      end

      # Calls of the built-in instance_exec, whichever method reaches it.
      def native_calls(&)
        count = 0
        trace = TracePoint.new(:c_call) { |tp| count += 1 if tp.method_id == :instance_exec }
        trace.enable(&)
        count
      end

      it "sees every action call from a class, inherited, or prepended override" do
        log = []
        hook = recorder(log)
        overriding = [
          word_lexer { include hook },
          word_lexer { prepend hook },
          word_lexer(Class.new(Flexr::Lexer) { include hook }),
          word_lexer { define_method(:instance_exec, hook.instance_method(:instance_exec)) }
        ]

        overriding.each do |lexer|
          log.clear
          expect(lexer.new("ab 12 c").tokens).to eq([[:WORD, "ab"], [:NUMBER, 12], [:WORD, "c"]])
          expect(log).to eq(old_calls(lexer, "ab 12 c"))
        end
      end

      it "sees action calls from overrides installed after the class bound its actions" do
        log = []
        hook = recorder(log)
        base = Class.new(Flexr::Lexer)
        later = [
          [word_lexer, ->(lexer) { lexer.prepend(hook) }],
          [word_lexer, ->(lexer) { lexer.include(hook) }],
          [word_lexer, ->(lexer) { lexer.define_method(:instance_exec, hook.instance_method(:instance_exec)) }],
          [word_lexer(base), ->(_lexer) { base.define_method(:instance_exec, hook.instance_method(:instance_exec)) }]
        ]

        later.each do |lexer, install|
          expect(native_calls { expect(lexer.new("ab 1").tokens.length).to eq(2) }).to eq(0)
          scanner = lexer.new("ab 12 c")
          expect(scanner.next_token).to eq([:WORD, "ab"])
          install.call(lexer)
          log.clear
          expect(scanner.tokens).to eq([[:NUMBER, 12], [:WORD, "c"]])
          expect(log).to eq(old_calls(lexer, " 12 c"))
          log.clear
          lexer.new("ab 12 c").tokens
          expect(log).to eq(old_calls(lexer, "ab 12 c"))
        end
      end

      it "sees action calls from singleton overrides of one lexer instance" do
        log = []
        hook = recorder(log)
        lexer = word_lexer
        installs = [
          ->(scanner) { scanner.define_singleton_method(:instance_exec, hook.instance_method(:instance_exec)) },
          ->(scanner) { scanner.extend(hook) },
          ->(scanner) { scanner.singleton_class.prepend(hook) },
          ->(scanner) { scanner.singleton_class.include(hook) },
          ->(scanner) { scanner.instance_eval { class << self; self; end }.class_eval { prepend hook } }
        ]

        installs.each do |install|
          scanner = lexer.new("ab 12 c")
          expect(scanner.next_token).to eq([:WORD, "ab"])
          install.call(scanner)
          log.clear
          expect(scanner.tokens).to eq([[:NUMBER, 12], [:WORD, "c"]])
          expect(log).to eq(old_calls(lexer, " 12 c"))
        end
        log.clear
        expect(native_calls { lexer.new("ab 12").tokens }).to eq(0)
        expect(log).to be_empty
      end

      it "sees an override that a module gains after a lexer included it" do
        log = []
        helpers = Module.new { def shout(value) = value.upcase }
        lexer = Class.new(Flexr::Lexer) do
          include helpers
          rule(/[a-z]+/) { emit :WORD, shout(text) }
        end
        scanner = lexer.new("ab cd".delete(" "))

        helpers.define_method(:instance_exec, recorder(log).instance_method(:instance_exec))
        expect(scanner.tokens).to eq([[:WORD, "ABCD"]])
        expect(log).to eq([lexer.__flexr_rules.first.action])
      end

      it "raises as instance_exec did when a lexer undefines it" do
        lexer = word_lexer
        expect(lexer.new("ab").tokens).to eq([[:WORD, "ab"]])
        lexer.undef_method(:instance_exec)

        expect { lexer.new("ab").tokens }.to raise_error(NoMethodError, /instance_exec/)
      end

      it "keeps the fast path, execute hooks, incremental reuse, and instance state of other lexers" do
        counting = Class.new(Flexr::Lexer) do
          rule(/[a-z]+/) { emit :WORD, (@words = (@words || 0) + 1) }
          rule(/\n/) { emit :NEWLINE, @words }
        end
        words = word_lexer
        log = []
        hook = recorder(log)
        word_lexer { prepend(hook) }.new("ab").tokens
        seen = []
        scanner = counting.new("ab cd\nef".delete(" "))
        scanner.singleton_class.prepend(Module.new { define_method(:execute) { |rule| (seen << rule.index) && super(rule) } })

        expect(native_calls { expect(counting.new("a\nb").tokens).to eq([[:WORD, 1], [:NEWLINE, 1], [:WORD, 2]]) }).to eq(0)
        expect(scanner.tokens).to eq([[:WORD, 1], [:NEWLINE, 1], [:WORD, 2]])
        expect(seen).to eq([0, 1, 0])
        expect(counting.new("a").tokens).to eq([[:WORD, 1]])
        document = words.incremental("ab 12 cd", pure_actions: true)
        edited = document.relex(Flexr::Runtime::Edit.new(start_byte: 0, end_byte: 2, replacement: "xyz"))
        expect(edited.tokens).to eq(words.new("xyz 12 cd").tokens)
        expect(edited.send(:entries)).not_to be_nil
        expect(native_calls { words.new("ab 12").tokens }).to eq(0)
      end
    end
  end
end
