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
      require "flexr"
      class LoadBoundaryLexer < Flexr::Lexer
        rule("if", emit: :IF)
        rule(/[a-z]+/, emit: :WORD)
      end
    RUBY

    run_generated(source, <<~'RUBY')
      before = $LOADED_FEATURES.dup
      load ARGV.fetch(0)
      forbidden = %r{/flexr/(?:automaton/(?:compiler|dfa_operations)\.rb|regexp/|unicode/(?!version\.rb)|runtime/(?:contextual_regexp|error_continuation)\.rb|trace\.rb)}
      abort "wrong generated tokens" unless LoadBoundaryLexer.new("if").tokens == [[:IF, "if"]]
      on_demand = %r{
        /flexr/(?:action_resolver|diagnostics|automaton/(?:accel|left_context|whole_token))\.rb\z |
        /flexr/runtime/(?:errors|interpreter|location|push|tagged_captures|token)\.rb\z |
        /json\.rb\z
      }x
      loaded = ($LOADED_FEATURES - before).grep(on_demand)
      abort "compiled scan loaded optional files: #{loaded.join(', ')}" unless loaded.empty?
      abort "wrong fallback token" unless LoadBoundaryLexer.new("if").next_token(expect: [:WORD]) == [:WORD, "if"]
      abort "fallback did not load interpreter" unless $LOADED_FEATURES.any? { |path| path.end_with?("/flexr/runtime/interpreter.rb") }
      loaded = $LOADED_FEATURES.grep(forbidden)
      abort "loaded optional files: #{loaded.join(', ')}" unless loaded.empty?
    RUBY
  end

  it "loads structured tokens and the interpreter when first used in a Ractor" do
    skip "requires reliable parallel dispatch on CRuby 4.0.6 or newer" if Gem::Version.new(RUBY_VERSION) < Gem::Version.new("4.0.6")

    source = <<~RUBY
      require "flexr"
      class LoadBoundaryLexer < Flexr::Lexer
        token_kind :struct
        rule("if", emit: :IF)
        rule(/[a-z]+/, emit: :WORD)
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
      require "flexr/runtime"
      class LoadBoundaryLexer < Flexr::Lexer
        rule(/ab[cd]/, emit: :WORD)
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

  it "loads the Unicode property data at first match for a compiled firstmatch lexer" do
    source = <<~'RUBY'
      require "flexr"
      class LoadBoundaryLexer < Flexr::Lexer
        backend :firstmatch
        rule(/\p{Greek}+/, emit: :WORD)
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

  it "restores nested lookbehind data and replays captures from a compiled lexer" do
    source = <<~RUBY
      require "flexr/runtime"
      class LoadBoundaryLexer < Flexr::Lexer
        rule(/é/, skip: true)
        rule(/(?<=(?<prefix>é))(?<body>a)|(?<fallback>a)/) { emit :LETTER, captures }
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
      specification = File.join(directory, "lexer.flexr.rb")
      artifact = File.join(directory, "lexer.generated.rb")
      File.write(specification, source)
      Flexr::Generator.new(specification, output: artifact).generate
      _stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script, artifact)
      expect(status).to be_success, stderr
    end
  end
end
