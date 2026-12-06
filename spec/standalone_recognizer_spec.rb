# frozen_string_literal: true

require "open3"
require "parser/ruby25"
require "stringio"

RSpec.describe "standalone recognizer generation" do
  around do |example|
    Dir.mktmpdir("flexr-standalone-recognizer") do |directory|
      @directory = directory
      example.run
    end
  end

  let(:output) { File.join(@directory, "recognizer.rb") }
  let(:rules) do
    <<~'RUBY'
      rule("if", emit: :IF)
      rule(/[a-z]+/, emit: :WORD)
      rule("then", emit: :THEN, priority: 1)
      rule(/%([a-z]+-)*[a-z]+/, emit: :DIRECTIVE)
      rule(/\xFF/n, emit: :RAW)
    RUBY
  end

  def source(body, encoding: "BINARY")
    <<~RUBY
      module Grammar
        class Lexer
          class Recognizer < Flexr::Lexer
            encoding Encoding::#{encoding}
            #{body}
          end
        end
      end
    RUBY
  end

  def generate(spec)
    path = File.join(@directory, "rules.flexr.rb")
    File.write(path, spec)
    error = StringIO.new
    status = Flexr::CLI.run(["generate", "--recognizer", path, "-o", output], out: StringIO.new, err: error)
    [status, error.string]
  end

  it "generates compact, deterministic Ruby 2.5 source" do
    status, error = generate(source(rules))
    expect(status).to eq(0), error
    generated = File.binread(output)
    expect(generated.bytesize).to be < 6 * 1024
    expect(Parser::Ruby25.parse(generated)).to be_a(Parser::AST::Node)
    expect(generate(source(rules))).to eq([0, ""])
    expect(File.binread(output)).to eq(generated)
  end

  it "matches the runtime recognizer at every byte offset without loading gems" do
    spec = source(rules)
    status, error = generate(spec)
    expect(status).to eq(0), error
    input = "éif ifx then thenx %a-b-\xFF!".b
    namespace = Module.new
    namespace.module_eval(spec)
    reference = namespace.const_get(:Grammar)::Lexer::Recognizer.recognizer
    expected = (0..input.bytesize).map { |offset| reference.match(input, offset) }

    script = <<~RUBY
      load ARGV.fetch(0)
      text = STDIN.binmode.read.force_encoding(Encoding::UTF_8)
      results = (0..text.bytesize).map { |offset| Grammar::Lexer::Recognizer.match(text, offset) }
      print results.inspect
    RUBY
    environment = { "RUBYOPT" => nil, "RUBYLIB" => nil }
    out, err, child = Open3.capture3(environment, RbConfig.ruby, "--disable-gems", "-e", script, output, stdin_data: input)
    expect(child).to be_success, err
    expect(out).to eq(expected.inspect)
  end

  it "validates inputs and offsets like a runtime recognizer" do
    status, error = generate(source(rules))
    expect(status).to eq(0), error
    scope = Module.new
    scope.const_set(:Grammar, Module.new).const_set(:Lexer, Class.new)
    scope.module_eval(File.read(output), output)
    recognizer = scope.const_get(:Grammar)::Lexer::Recognizer

    expect { recognizer.match(nil, 0) }.to raise_error(TypeError)
    expect { recognizer.match("if", 0.5) }.to raise_error(TypeError)
    expect { recognizer.match("if", -1) }.to raise_error(RangeError)
    expect { recognizer.match("if", 3) }.to raise_error(RangeError)
  end

  {
    "an anchored rule" => 'rule(/^line$/, emit: :LINE)',
    "a trailing context" => 'rule("a", followed_by: "b", emit: :HEAD)',
    "an action block" => 'rule("!") { raise "action executed" }',
    "a Ruby macro in the lexer body" => "install_rules",
    "a skipped rule" => 'rule(/ +/, skip: true)',
    "an exclusive state" => 'state(:body) { rule("!", emit: :BANG) }',
    "the firstmatch backend" => "backend :firstmatch"
  }.each do |description, declaration|
    it "rejects #{description} without replacing an existing recognizer" do
      File.binwrite(output, "previous recognizer")
      status, error = generate(source("#{rules}\n#{declaration}"))
      expect(status).to eq(Flexr::CLI::EXIT_FAILURE), error
      expect(error).not_to be_empty
      expect(File.binread(output)).to eq("previous recognizer")
    end
  end

  it "yields the winning kind and end offset and returns the block result" do
    status, error = generate(source(rules))
    expect(status).to eq(0), error
    scope = Module.new
    scope.module_eval(File.read(output), output)
    recognizer = scope.const_get(:Grammar)::Lexer::Recognizer

    expect(recognizer.match(" if", 1) { |kind, ending| "#{kind}@#{ending}" }).to eq("IF@3")
    expect(recognizer.match("!", 0) { raise "unexpected match" }).to be_nil
  end

  it "uses Ruby's input types when a host namespace defines its own Integer" do
    status, error = generate(source(rules))
    expect(status).to eq(0), error
    scope = Module.new
    scope.const_set(:Grammar, Module.new).const_set(:Integer, Class.new)
    scope.module_eval(File.read(output), output)

    expect(scope.const_get(:Grammar)::Lexer::Recognizer.match("if", 0)).to eq([:IF, 2])
  end

  it "requires lexical nesting for namespaced recognizers" do
    status, error = generate(<<~RUBY)
      module Grammar
      end
      class Grammar::Words < Flexr::Lexer
        encoding Encoding::BINARY
        rule("x", emit: :X)
      end
    RUBY
    expect(status).to eq(Flexr::CLI::EXIT_FAILURE), error
    expect(error).to include("nested")
    expect(File).not_to exist(output)
  end

  it "rejects character-based rules for a byte recognizer" do
    status, error = generate(source('rule(/./, emit: :CHAR)', encoding: "UTF_8"))
    expect(status).to eq(Flexr::CLI::EXIT_FAILURE), error
    expect(error).not_to be_empty
    expect(File).not_to exist(output)
  end
end
