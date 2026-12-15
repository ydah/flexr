# frozen_string_literal: true

require "bundler"
require "open3"
require "stringio"

RSpec.describe "isolated standalone runtime" do
  around do |example|
    Dir.mktmpdir do |dir|
      @spec = File.join(dir, "words.flexr")
      @output = File.join(dir, "words.rb")
      example.run
    end
  end

  let(:source) do
    <<~SPEC
      %token_kind struct
      %%
      " "  [channel: :space] emit :space
      "字"  emit :LETTER
      Flexr  emit :LITERAL, "::Flexr"
      %%
      module Example
        class Host
          class Words < ::Flexr::Lexer
            LABEL = :Flexr
            TYPE = ::Flexr::Lexer
          end
        end
      end
    SPEC
  end

  def generate(spec, *flags)
    File.write(@spec, spec)
    errors = StringIO.new
    status = Flexr::CLI.run(["generate", @spec, "--isolate-runtime", *flags, "-o", @output], err: errors)
    [status, errors.string]
  end

  [[], %w[--target-ruby 2.5]].each do |target|
    it "loads with or without the gem on the #{target.last || 'default'} target" do
      status, error = generate(source, "--standalone", *target)
      expect(status).to eq(0), error
      script = <<~SCRIPT
        module Example
          class Host
            String = Class.new
          end
        end
        mode = ARGV.fetch(1)
        require "flexr" if mode == "before"
        real = ::Flexr::Runtime::Location if defined?(::Flexr)
        load ARGV.fetch(0)
        abort "global runtime leaked" if mode != "before" && defined?(::Flexr)
        require "flexr" if mode == "after"

        lexer = Example::Host::Words
        abort "changed symbol" unless lexer::LABEL == :Flexr
        abort "unbound reference" unless lexer::TYPE == lexer.superclass
        if defined?(Example::Host::WordsRuntime::Runtime::Boundary)
          abort "isolated runtime modules disable optimized scanning" unless Example::Host::WordsRuntime::Runtime::Boundary.standard_lexer?(lexer)
        end
        pair = lexer.new("字Flexr").tokens.map { |token| [token.type, token.value] }
        abort pair.inspect unless pair == [[:LETTER, "字"], [:LITERAL, "::Flexr"]]
        if defined?(::Flexr)
          abort "gem runtime was changed" if real && !real.equal?(::Flexr::Runtime::Location)
          abort "lexer depends on the gem" if lexer < ::Flexr::Lexer
          other = Class.new(::Flexr::Lexer) { rule("x", emit: :X) }
          abort "gem broke after loading the artifact" unless other.new("x").tokens == [[:X, "x"]]
        end
      SCRIPT
      %w[alone before after].each do |mode|
        args = mode == "alone" ? ["--disable-gems"] : ["-I#{File.expand_path('../lib', __dir__)}"]
        _, error, result = Open3.capture3(Bundler.unbundled_env, RbConfig.ruby, *args, "-e", script, @output, mode, unsetenv_others: true)
        expect(result).to be_success, "#{mode}: #{error}"
      end
    end
  end

  it "loads two isolated lexers in one host namespace" do
    status, error = generate(source, "--standalone")
    expect(status).to eq(0), error
    first = "#{@output}.first"
    File.rename(@output, first)
    status, error = generate(source.sub("class Words", "class Other"), "--standalone")
    expect(status).to eq(0), error
    script = <<~SCRIPT
      ARGV.each { |path| load path }
      words = Example::Host::Words
      other = Example::Host::Other
      abort "runtime shared" if words.superclass.equal?(other.superclass)
      abort "recognition differs" unless words.new("字").next_token.type == other.new("字").next_token.type
    SCRIPT
    _, error, child = Open3.capture3(Bundler.unbundled_env, RbConfig.ruby, "--disable-gems", "-e", script, first, @output, unsetenv_others: true)
    expect(child).to be_success, error
  end

  it "refuses to overwrite a constant already defined by the host" do
    status, error = generate(source, "--standalone")
    expect(status).to eq(0), error
    script = <<~SCRIPT
      module Example
        class Host
          WordsRuntime = Module.new.freeze
        end
      end
      begin
        load ARGV.fetch(0)
        abort "collision not reported"
      rescue LoadError => error
        abort error.message unless error.message.include?("WordsRuntime is already defined")
      end
    SCRIPT
    _, error, child = Open3.capture3(Bundler.unbundled_env, RbConfig.ruby, "--disable-gems", "-e", script, @output, unsetenv_others: true)
    expect(child).to be_success, error
  end

  it "requires nested declarations and static standalone generation" do
    File.write(@output, "previous output")
    [
      [source, [], /standalone/],
      [source, %w[--standalone --eval], /remove --eval/],
      [source, %w[--target js], /--isolate-runtime/],
      ["#{source}\nBASE = ::Flexr::Lexer", %w[--standalone], /outside the lexer/],
      [source.sub("class Host", "class Host < Object"), %w[--standalone], /nested module or class/],
      [source.sub("module Example\n  class Host", "module Example::Grammar\n  class Host"), %w[--standalone], /nested module or class/]
    ].each do |spec, flags, message|
      status, error = generate(spec, *flags)
      expect(status).not_to eq(0)
      expect(error).to match(message)
      expect(File.read(@output)).to eq("previous output")
    end
  end
end
