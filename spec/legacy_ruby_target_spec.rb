# frozen_string_literal: true

require "bundler"
require "json"
require "open3"
require "rbconfig"
require "stringio"

RSpec.describe "legacy Ruby targets" do
  around do |example|
    Dir.mktmpdir("flexr-legacy-ruby-") do |directory|
      @directory = directory
      example.run
    end
  end

  let(:source) do
    <<~'RUBY'
      %token_kind struct
      %%
      [ \n]+  skip
      [éλ]+   emit :WORD
      "!"     emit :BANG
      %%
      class LegacyTargetLexer < Flexr::Lexer
      end
    RUBY
  end
  let(:output) { File.join(@directory, "lexer.rb") }

  def run_generate(spec, *flags)
    path = File.join(@directory, "lexer.flexr")
    File.binwrite(path, spec)
    errors = StringIO.new
    status = Flexr::CLI.run(["generate", path, *flags, "-o", output], out: StringIO.new, err: errors)
    [status, errors.string]
  end

  %w[2.5 3.0].each do |target|
    it "generates a standalone artifact with structured token parity for Ruby #{target}" do
      status, error = run_generate(source, "--standalone", "--target-ruby", target)
      expect(status).to eq(0), error

      content = "éλ\n !é"
      input = File.join(@directory, "input.txt")
      File.binwrite(input, content)
      lexer = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", source))::LegacyTargetLexer
      expected = lexer.new(content, filename: "input.txt").tokens.map { |token| [token.type, token.value, token.location.to_h] }
      script = <<~RUBY
        require "json"
        load ARGV.fetch(0)
        text = File.binread(ARGV.fetch(1)).force_encoding(Encoding::UTF_8)
        tokens = LegacyTargetLexer.new(text, filename: "input.txt").tokens
        puts JSON.generate(tokens.map { |token| [token.type, token.value, token.location.to_h] })
      RUBY
      environment = {"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil}
      stdout, stderr, child_status = Open3.capture3(environment, RbConfig.ruby, "--disable-gems", "-e", script, output, input)

      expect(child_status).to be_success, stderr
      expect(JSON.parse(stdout)).to eq(JSON.parse(JSON.generate(expected)))
    end
  end

  it "builds a legacy scanner with Syntrix alone" do
    require "syntrix"
    path = File.join(@directory, "lexer.flexr")
    File.write(path, source)
    root = File.expand_path("../lib", __dir__)
    syntrix = File.dirname($LOADED_FEATURES.find { |file| file.end_with?("/syntrix.rb") })
    script = <<~'RUBY'
      module ParserGuard
        def require(name)
          abort "unexpected dependency: #{name}" if name.to_s.match?(%r{\A(?:ripper|parser|prism)(?:/|\z)})
          super
        end
      end
      Kernel.prepend(ParserGuard)
      require "flexr"
      Flexr::Generator.new(ARGV.first, options: { standalone: true, target_ruby: "2.5" }).generate
    RUBY
    env = { "BUNDLER_SETUP" => nil, "RUBYLIB" => nil, "RUBYOPT" => nil }
    _, error, status = Open3.capture3(env, RbConfig.ruby, "--disable-gems", "-I#{root}", "-I#{syntrix}", "-e", script, path)
    expect(status).to be_success, error
  end

  it "explains how to upgrade an installed Syntrix without the public parser" do
    File.write(File.join(@directory, "syntrix.rb"), 'module Syntrix; VERSION = "0.1.0"; end')
    path = File.join(@directory, "lexer.flexr")
    File.write(path, source)
    File.write(output, "existing")
    env = { "BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil }
    _, error, status = Open3.capture3(env, RbConfig.ruby, "--disable-gems", "-Ilib", "-I#{@directory}", "exe/flexr",
      "generate", path, "-o", output, "--standalone", "--target-ruby", "2.5", "--format", "json")
    expect(status.exitstatus).to eq(1), error
    expect(JSON.parse(error)).to include(a_hash_including("code" => "FLEXR-E037", "help" => /syntrix.*0\.1\.1/))
    expect(File.read(output)).to eq("existing")
  end

  it "generates without Syntrix and explains which transformations require it" do
    path = File.join(@directory, "lexer.flexr")
    File.write(path, source)
    env = Bundler.unbundled_env.merge(
      "GEM_HOME" => @directory, "GEM_PATH" => @directory,
      "RUBYGEMS_GEMDEPS" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil, "RUBYOPT" => nil
    )
    isolated = {unsetenv_others: true}
    probe = 'abort "syntrix is installed" unless Gem::Specification.find_all_by_name("syntrix").empty?'
    _, error, status = Open3.capture3(env, RbConfig.ruby, "-e", probe, isolated)
    expect(status).to be_success, error

    root = File.expand_path("..", __dir__)
    command = [RbConfig.ruby, "-I#{root}/lib", "#{root}/exe/flexr", "generate", path, "-o", output]
    _, error, status = Open3.capture3(env, *command, isolated)
    expect(status).to be_success, error
    original = File.binread(output)

    nested = source.sub("class LegacyTargetLexer", "module Outer\nclass LegacyTargetLexer")
    [
      [source, %w[--standalone --target-ruby 2.5]],
      ["#{nested}end\n", %w[--standalone --isolate-runtime]],
      ["#{source}__END__\nexample\n", []]
    ].each do |input, flags|
      File.write(path, input)
      _, error, status = Open3.capture3(env, *command, *flags, "--format", "json", isolated)
      expect(status.exitstatus).to eq(1), error
      expect(JSON.parse(error)).to include(a_hash_including("code" => "FLEXR-E037", "help" => /syntrix.*bundle install/))
      expect(File.binread(output)).to eq(original)
    end
  end

  [
    [%w[--target-ruby 2.5], /standalone/],
    [%w[--standalone --eval --target-ruby 3.0], /static|eval/],
    [%w[--standalone --target-ruby 2.4], /2\.4/]
  ].each do |flags, message|
    it "rejects #{flags.join(' ')} without replacing the output" do
      File.binwrite(output, "existing output")
      status, error = run_generate(source, *flags)

      expect(status).not_to eq(0)
      expect(error.lines.first).to match(message)
      expect(File.binread(output)).to eq("existing output")
    end
  end

  it "points to the source range of syntax introduced after the target Ruby" do
    spec = "#{source}\ndef forward(&)\n  listen(&)\nend\n"
    status, error = run_generate(spec, "--standalone", "--target-ruby", "3.0", "--format", "json")

    expect(status).not_to eq(0)
    expect(error).to start_with("[")
    diagnostic = JSON.parse(error).find { |item| item.fetch("severity") == "error" }
    first, last = diagnostic.fetch("location")
    expect(diagnostic.fetch("code")).to eq("FLEXR-E035")
    expect(diagnostic.fetch("note")).to include("anonymous block parameter")
    expect(spec.byteslice(first...last)).to eq("&")
    expect(File).not_to exist(output)
  end

  it "points at the firstmatch directive after other configuration" do
    spec = source.sub("%%", "%backend firstmatch\n%%")
    status, error = run_generate(spec, "--standalone", "--target-ruby", "2.5", "--format", "json")

    expect(status).not_to eq(0)
    diagnostic = JSON.parse(error).first
    first, last = diagnostic.fetch("location")
    expect(spec.byteslice(first...last)).to eq("%backend firstmatch")
  end

  it "points to Ractor-specific code in a legacy standalone specification" do
    spec = "#{source}\nFlexr::Generated.shareable!(LegacyTargetLexer)\n"
    status, error = run_generate(spec, "--standalone", "--target-ruby", "2.5", "--format", "json")

    expect(status).not_to eq(0)
    expect(error).to start_with("[")
    diagnostic = JSON.parse(error).find { |item| item.fetch("severity") == "error" }
    first, last = diagnostic.fetch("location")
    expect(spec.byteslice(first...last)).to include("shareable!")
    expect(File).not_to exist(output)
  end

  it "rejects removed calls but leaves unrelated names and comments alone" do
    code = "#{source}\n# Ractor\nExample.incremental\nlabel = :parallel_tokens\n"
    status, error = run_generate(code, "--standalone", "--target-ruby", "3.0")
    expect(status).to eq(0), error

    %w[LegacyTargetLexer.incremental parallel_tokens Ractor.new].each do |call|
      status, error = run_generate("#{code}#{call}\n", "--standalone", "--target-ruby", "3.0", "--format", "json")
      expect(status).not_to eq(0)
      expect(JSON.parse(error).first.fetch("message")).to include("requires a modern runtime")
    end
  end

  it "keeps alignment and comments when lowering one-line methods" do
    require "flexr/source/legacy_ruby"
    input = "def id(x)  = \t x\n  def value = 42\ndef other; 1; end # unchanged\n"
    expected = "def id(x)  ; \t x; end\n  def value ; 42; end\ndef other; 1; end # unchanged\n"
    expect(Flexr::Source::LegacyRuby.new("2.5").lower(input)).to eq(expected)
  end

  it "removes indentation with a deleted method while preserving surrounding code and heredoc whitespace" do
    require "flexr/source/legacy_ruby"
    literal = "  VALUE = <<TEXT\n \t \n    def incremental\nTEXT\n"
    body = "  def self.incremental\n    :ignored\n  end\n"
    inline = "  def self.shareable!; end # keep this comment\n"
    input = "class Example\n#{body}#{inline}#{literal}end\n"

    expect(Flexr::Source::LegacyRuby.new("2.5").lower(input)).to eq("class Example\n\n   # keep this comment\n#{literal}end\n")
  end

  it "replays named captures with the legacy MatchData API" do
    spec = <<~RUBY
      %%
      é(?<letter>λ)  emit :LETTER, [captures.fetch(:letter), capture_data.byteoffset(:letter)]
      %%
      class LegacyTargetLexer < Flexr::Lexer
      end
    RUBY
    status, error = run_generate(spec, "--standalone", "--target-ruby", "2.5")
    expect(status).to eq(0), error

    script = <<~RUBY
      class MatchData
        alias_method :named_captures_with_keywords, :named_captures
        undef_method :byteoffset

        def named_captures
          named_captures_with_keywords
        end
      end

      load ARGV.fetch(0)
      tokens = LegacyTargetLexer.new("éλ", cancellation: -> { false }).tokens
      puts JSON.generate(tokens)
    RUBY
    environment = {"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil}
    stdout, stderr, child_status = Open3.capture3(environment, RbConfig.ruby, "--disable-gems", "-e", script, output)

    expect(child_status).to be_success, stderr
    expect(JSON.parse(stdout)).to eq([["LETTER", ["λ", [2, 4]]]])
  end

  it "feeds a lexer with the Ruby 2.5 Fiber API" do
    status, error = run_generate(source, "--standalone", "--target-ruby", "2.5")
    expect(status).to eq(0), error

    script = <<~RUBY
      class << Fiber
        alias_method :new_with_options, :new
        undef_method :scheduler

        def new(&body)
          new_with_options(&body)
        end
      end

      load ARGV.fetch(0)
      lexer = LegacyTargetLexer.push
      tokens = lexer.feed("é") + lexer.feed("λ!") + lexer.finish
      puts JSON.generate(tokens.map(&:value))
    RUBY
    environment = {"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil}
    stdout, stderr, child_status = Open3.capture3(environment, RbConfig.ruby, "--disable-gems", "-e", script, output)

    expect(child_status).to be_success, stderr
    expect(JSON.parse(stdout)).to eq(["éλ", "!"])
  end

  it "points to a Unicode property that may be unavailable in the target's regex engine" do
    spec = <<~'RUBY'
      %%
      \p{Kawi}+  emit :LETTER
      %%
      class LegacyTargetLexer < Flexr::Lexer
      end
    RUBY
    status, error = run_generate(spec, "--standalone", "--target-ruby", "3.0", "--format", "json")

    expect(status).not_to eq(0)
    diagnostic = JSON.parse(error).find { |item| item.fetch("severity") == "error" }
    first, last = diagnostic.fetch("location")
    expect(spec.byteslice(first...last)).to include('\p{Kawi}')
    expect(File).not_to exist(output)
  end

  it "accepts a literal property-like string in a regular expression" do
    spec = <<~'RUBY'
      %%
      \\p\{Kawi\}  emit :LITERAL
      %%
      class LegacyTargetLexer < Flexr::Lexer
      end
    RUBY
    status, error = run_generate(spec, "--standalone", "--target-ruby", "2.5")

    expect(status).to eq(0), error
  end

  it "keeps the record initializer under one defined in the record body" do
    require "flexr/source/legacy_ruby_record"
    record = Flexr::LegacyRubyRecord.define(:transitions, :ec) do
      def initialize(transitions:, ec:)
        super(transitions: transitions.freeze, ec: ec)
      end
    end

    value = record.new(transitions: [1], ec: 2)

    expect(value).to be_frozen
    expect([value.transitions, value.ec]).to eq([[1], 2])
    expect { record.new(transitions: [], ec: 0, extra: 1) }.to raise_error(ArgumentError)
  end
end
