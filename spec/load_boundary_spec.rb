# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe "load boundaries" do
  let(:lib) { File.expand_path("../lib", __dir__) }

  it "keeps build tools and Unicode tables out of the default runtime load" do
    script = <<~'RUBY'
      require "flexr"
      forbidden = %w[
        flexr/generator.rb flexr/cli.rb flexr/importer.rb flexr/rake_task.rb
        flexr/source.rb flexr/codegen.rb unicode/data/properties.rb unicode/data/case_folding.rb
      ]
      loaded = $LOADED_FEATURES.select { |path| forbidden.any? { |suffix| path.end_with?(suffix) } }
      abort "eagerly loaded: #{loaded.join(', ')}" unless loaded.empty?
      abort "generator autoload is missing" unless Flexr.autoload?(:Generator)

      class LoadBoundaryLexer < Flexr::Lexer
        rule(/[a-z]+/) { emit :WORD }
      end
      abort "wrong runtime tokens" unless LoadBoundaryLexer.new("abc").tokens == [[:WORD, "abc"]]
      loaded = $LOADED_FEATURES.select { |path| forbidden.any? { |suffix| path.end_with?(suffix) } }
      abort "ASCII compilation loaded optional files: #{loaded.join(', ')}" unless loaded.empty?
    RUBY

    _stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
    expect(status).to be_success, stderr
  end

  it "scans with a compiled lexer before loading the interpreter, compiler, or regexp code" do
    source = <<~RUBY
      %%
      "if"  emit :IF
      [a-z]+  emit :WORD
      %%
      class LoadBoundaryLexer < Flexr::Lexer
      end
    RUBY

    run_generated(source, <<~'RUBY')
      before = $LOADED_FEATURES.dup
      load ARGV.fetch(0)
      forbidden = %r{/flexr/(?:automaton/(?:compiler|dfa_operations)\.rb|regexp/|unicode/(?!version\.rb)|runtime/(?:contextual_regexp|error_continuation)\.rb|trace\.rb)}
      deferred = %r{/flexr/runtime/(?:backup_memo|buffer|checkpoint|delimiters|input_stack|indentation|lazy_compilation|whole_token)\.rb\z}
      abort "generated artifact loaded scanner helpers" unless ($LOADED_FEATURES - before).grep(deferred).empty?
      abort "missing profiled UTF-8 acceleration" unless defined?(Flexr::Runtime::VERIFIED_OFFLOAD)
      error_writer = LoadBoundaryLexer.instance_method(:on_error=)
      regexp_extensions = %r{/flexr/(?:runtime/lookbehind|generated/tagged_capture_programs|automaton/lookahead)\.rb\z}
      abort "generated artifact loaded optional regexp helpers" unless ($LOADED_FEATURES - before).grep(regexp_extensions).empty?
      abort "wrong generated tokens" unless LoadBoundaryLexer.new("if").tokens == [[:IF, "if"]]
      abort "error handler signature changed" unless error_writer.parameters == LoadBoundaryLexer.instance_method(:on_error=).parameters
      on_demand = %r{
        /flexr/(?:action_resolver|diagnostics|automaton/(?:accel|left_context|whole_token))\.rb\z |
        /flexr/runtime/(?:action_methods|errors|interpreter|location|push|reject|tagged_captures|token|token_filters)\.rb\z |
        /json\.rb\z
      }x
      loaded = ($LOADED_FEATURES - before).grep(on_demand)
      abort "compiled scan loaded optional files: #{loaded.join(', ')}" unless loaded.empty?
      scanner = LoadBoundaryLexer.new("if")
      def scanner.checkpoint
        raise "first call reentered the override" if @called
        @called = true
        super
      end
      bookmark = scanner.checkpoint
      abort "wrong token" unless scanner.next_token == [:IF, "if"]
      abort "lost checkpoint" unless scanner.restore(bookmark).next_token == [:IF, "if"]
      scanner.push_input("else")
      abort "wrong nested input" unless scanner.next_token == [:WORD, "else"]
      abort "wrong fallback token" unless LoadBoundaryLexer.new("if").next_token(expect: [:WORD]) == [:WORD, "if"]
      abort "fallback did not load interpreter" unless $LOADED_FEATURES.any? { |path| path.end_with?("/flexr/runtime/interpreter.rb") }
      loaded = $LOADED_FEATURES.grep(forbidden)
      abort "loaded optional files: #{loaded.join(', ')}" unless loaded.empty?
    RUBY
  end

  it "compiles a runtime lexer lazily after loading the generated runtime" do
    script = <<~RUBY
      require "flexr/generated_runtime"
      plain = Class.new(Flexr::Lexer) { rule(/a+/, emit: :A) }
      abort "wrong longest token" unless plain.new("aa", chunk_size: 1).next_token == [:A, "aa"]
      abort "forced eager compilation" if plain.__flexr_compiled
    RUBY

    _out, err, result = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
    expect(result).to be_success, err
  end

  it "installs buffer extensions when an application already required the buffer" do
    script = <<~RUBY
      require "flexr/runtime/buffer"
      buffer = Flexr::Runtime::Buffer
      require "flexr/generated_runtime"
      require "flexr/runtime/input_stack"
      memo = buffer.new("".freeze).backup_memo(Object.new)
      abort "backup memo unavailable" unless memo.is_a?(Flexr::Runtime::BackupMemo)
    RUBY

    _out, err, result = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
    expect(result).to be_success, err
  end

  it "supports filtered rules and rejection when the generated runtime was loaded first" do
    declarations = [
      <<~RUBY,
        rule("x", after_token: [nil], emit: :FIRST)
        rule("x", emit: :REST)
      RUBY
      <<~RUBY
        option Class.new(BasicObject) { def to_sym = :reject }.new
        def choose
          reject! unless byte_pos == 1
          emit :FIRST
        end
        rule("x") { choose }
        rule("x", emit: :REST)
      RUBY
    ]
    declarations.each do |declaration|
      script = <<~RUBY
        require "flexr/generated_runtime"
        class DeferredLexer < Flexr::Lexer
          #{declaration}
        end
        abort "wrong tokens" unless DeferredLexer.new("xx").tokens == [[:FIRST, "x"], [:REST, "x"]]
      RUBY
      _out, err, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
      expect(status).to be_success, err
    end
  end

  it "uses the original runtime methods to decide whether to batch tokens" do
    source = <<~RUBY
      %backend direct
      %%
      "x"  emit :X
      %%
      class HookLexer < Flexr::Lexer
      end
    RUBY

    run_generated(source, <<~RUBY)
      require ARGV.fetch(0)
      module Flexr::Runtime
        def text = "runtime hook"
      end
      require "flexr/runtime/buffer"

      expected = [:X, "runtime hook"]
      abort "skipped the runtime hook" unless HookLexer.new(("x" * 128).freeze).tokens.first == expected
    RUBY
    run_generated(source, <<~RUBY)
      require "flexr/runtime/buffer"
      class Flexr::Runtime::Buffer
        def byteslice(range, length = nil) = "buffer hook"
      end
      require ARGV.fetch(0)

      expected = [:X, "buffer hook"]
      abort "skipped the buffer hook" unless HookLexer.new(("x" * 128).freeze).tokens.first == expected
    RUBY
  end

  it "loads StringScanner only when a declarative lexer uses acceleration" do
    source = <<~RUBY
      %%
      a+  emit :A
      b/c  emit :B
      c  skip
      %%
      class LoadBoundaryLexer < Flexr::Lexer
      end
    RUBY

    run_generated(source, <<~RUBY)
      require ARGV.fetch(0)
      abort "loaded StringScanner with the generated artifact" if defined?(StringScanner)
      abort "wrong first token" unless LoadBoundaryLexer.new("a").next_token == [:A, "a"]
      abort "loaded StringScanner on the DFA path" if defined?(StringScanner)

      text = "a" * 1024
      input, writer = IO.pipe
      writer << text << "bc"
      writer.close
      scans = 0
      trace = TracePoint.new(:call, :c_call) do |event|
        scans += 1 if event.method_id == :skip && event.self.class.name == "StringScanner"
      end
      tokens = trace.enable { LoadBoundaryLexer.new(input).tokens }
      abort "wrong accelerated tokens" unless tokens == [[:A, text], [:B, "b"]]
      abort "did not use StringScanner acceleration" unless scans.positive?
    RUBY
  end

  it "preserves the full load before Ruby code in a generated lexer body" do
    source = <<~RUBY
      %%
      "a"  emit :A
      %%
      class LoadBoundaryLexer < Flexr::Lexer
        SCANNER_AVAILABLE = defined?(::StringScanner)
      end
    RUBY

    run_generated(source, <<~RUBY)
      require ARGV.fetch(0)
      abort "runtime changed a passthrough constant" unless LoadBoundaryLexer::SCANNER_AVAILABLE == "constant"
      abort "wrong tokens" unless LoadBoundaryLexer.new("a").tokens == [[:A, "a"]]
    RUBY
  end

  it "loads structured tokens and the interpreter when first used in a Ractor" do
    skip "requires reliable parallel dispatch on CRuby 4.0.6 or newer" if Gem::Version.new(RUBY_VERSION) < Gem::Version.new("4.0.6")

    source = <<~RUBY
      %token_kind struct
      %%
      "if"  emit :IF
      [a-z]+  emit :WORD
      %%
      class LoadBoundaryLexer < Flexr::Lexer
      end
    RUBY

    run_generated(source, <<~'RUBY')
      load ARGV.fetch(0)
      Flexr::Generated.shareable!(LoadBoundaryLexer)
      result = Ractor.new do
        token = LoadBoundaryLexer.new("if", filename: "source").next_token(expect: [:WORD])
        [token.type, token.value, token.location.filename, token.location.byte_begin, token.location.byte_end]
      end.value
      abort "wrong located token: #{result.inspect}" unless result == [:WORD, "if", "source", 0, 2]
    RUBY
  end

  it "loads error continuation when a compiled lexer encounters unmatched input" do
    source = <<~RUBY
      %%
      ab[cd]  emit :WORD
      %%
      require "flexr/runtime"
      class LoadBoundaryLexer < Flexr::Lexer
      end
    RUBY

    run_generated(source, <<~RUBY)
      load ARGV.fetch(0)
      continuation = "/flexr/runtime/error_continuation.rb"
      abort "loaded error continuation at startup" if $LOADED_FEATURES.any? { |path| path.end_with?(continuation) }
      begin
        LoadBoundaryLexer.new("ab").tokens
        abort "expected incomplete-token error"
      rescue Flexr::LexError => error
        abort "wrong continuation" unless error.continuation.suffix == "c"
      end
      abort "missing error continuation" unless $LOADED_FEATURES.any? { |path| path.end_with?(continuation) }
    RUBY
  end

  it "loads the Unicode property data at first match for a compiled firstmatch lexer that tries its rules" do
    source = <<~'RUBY'
      %backend firstmatch
      %%
      \p{Greek}+$  emit :WORD
      %%
      class LoadBoundaryLexer < Flexr::Lexer
      end
    RUBY

    run_generated(source, <<~RUBY)
      load ARGV.fetch(0)
      properties = "/flexr/unicode/data/properties.rb"
      abort "loaded Unicode data at startup" if $LOADED_FEATURES.any? { |path| path.end_with?(properties) }
      abort "wrong Unicode tokens" unless LoadBoundaryLexer.new("αβ").tokens == [[:WORD, "αβ"]]
      abort "missing Unicode data" unless $LOADED_FEATURES.any? { |path| path.end_with?(properties) }
    RUBY
  end

  it "does not load the Unicode property data for a compiled firstmatch lexer with ordered tables" do
    source = <<~'RUBY'
      %backend firstmatch
      %%
      \p{Greek}+  emit :WORD
      %%
      class LoadBoundaryLexer < Flexr::Lexer
      end
    RUBY

    run_generated(source, <<~RUBY)
      load ARGV.fetch(0)
      properties = "/flexr/unicode/data/properties.rb"
      abort "wrong Unicode tokens" unless LoadBoundaryLexer.new("αβ").tokens == [[:WORD, "αβ"]]
      abort "loaded Unicode data" if $LOADED_FEATURES.any? { |path| path.end_with?(properties) }
    RUBY
  end

  it "restores nested lookbehind data and replays captures from a compiled lexer" do
    source = <<~RUBY
      %%
      é  skip
      (?<=(?<prefix>é))(?<body>a)|(?<fallback>a)  emit :LETTER, captures
      %%
      require "flexr/runtime"
      class LoadBoundaryLexer < Flexr::Lexer
      end
    RUBY

    run_generated(source, <<~'RUBY')
      require "stringio"
      load ARGV.fetch(0)
      tokens = LoadBoundaryLexer.new(StringIO.new("éaa"), chunk_size: 1, retain_input: false).tokens
      expected = [
        [:LETTER, {prefix: "é", body: "a", fallback: nil}],
        [:LETTER, {prefix: nil, body: nil, fallback: "a"}]
      ]
      abort "wrong captures: #{tokens.inspect}" unless tokens == expected
      abort "loaded compiler" if $LOADED_FEATURES.any? { |path| path.end_with?("/flexr/automaton/compiler.rb") }
    RUBY
  end

  it "provides independent runtime, generator, and CLI entrypoints" do
    scripts = [
      'require "flexr/runtime"; abort unless defined?(Flexr::Lexer)',
      'require "flexr/generator"; abort unless defined?(Flexr::Generator)',
      'require "flexr/cli"; abort unless defined?(Flexr::CLI)'
    ]

    scripts.each do |script|
      _stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)
      expect(status).to be_success, stderr
    end
  end

  def run_generated(source, script)
    Dir.mktmpdir do |directory|
      specification = File.join(directory, "lexer.flexr")
      artifact = File.join(directory, "lexer.generated.rb")
      File.write(specification, source)
      Flexr::Generator.new(specification, output: artifact).generate
      _stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script, artifact)
      expect(status).to be_success, stderr
    end
  end

  it "loads the gem and standalone lexers without Ruby warnings" do
    Dir.mktmpdir do |directory|
      gem_lexer = 'require "flexr"; Class.new(Flexr::Lexer) { rule("a", emit: :A) }.new("a").tokens'
      commands = [["-Ilib", "-e", gem_lexer]]
      features = ["%option reject", "%option input_stack", "%option delegation", "%option dynamic_delimiters",
                  "%indentation newline: :NL, indent: :IN, dedent: :OUT", "%keywords ID \"if\"", "%backend firstmatch",
                  "%backend direct", "%token_kind struct"]
      features.each_with_index do |declaration, index|
        spec = File.join(directory, "lexer#{index}.flexr")
        File.write(spec, "#{declaration}\n%%\n[a-z]+  emit :ID\n[0-9]+/\"x\"  emit :NUMBER\n[ ]+  [channel: :space] emit :SPACE\n" \
                         "%%\nclass Quiet < Flexr::Lexer\nend\n")
        output = "#{spec}.rb"
        Flexr::Generator.new(spec, output: output, options: { standalone: true }).generate
        commands << ["-r", output, "-e", "Quiet.new('if 1x').tokens"]
      end
      environment = { "BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil }
      commands.each do |command|
        _output, errors, status = Open3.capture3(environment, RbConfig.ruby, "-w", *command)
        expect([status.success?, errors]).to eq([true, ""]), "#{command.join(' ')}\n#{errors}"
      end
    end
  end
end
