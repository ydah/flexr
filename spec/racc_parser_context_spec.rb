# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

RSpec.describe "Racc parser-state token selection" do
  let(:grammar_source) do
    <<~GRAMMAR
      class RaccContextParser
        token INTEGER PLUS MINUS
      rule
        expression
          : INTEGER                  { result = Integer(val[0]) }
          | expression PLUS INTEGER  { result = val[0] + Integer(val[2]) }
          | expression MINUS INTEGER { result = val[0] - Integer(val[2]) }
      end
      ---- header
      require "flexr/racc_integration"
      ---- inner
      include Flexr::RaccIntegration

      def parse(lexer)
        @lexer = lexer
        do_parse
      end

      def next_token
        next_token_from(@lexer)
      end
    GRAMMAR
  end

  let(:rules) do
    <<~LEXER
      rule(/[ \\t]+/, skip: true)
      rule(/-?[0-9]+/, emit: :INTEGER)
      rule("+", emit: :PLUS)
      rule("-", emit: :MINUS)
    LEXER
  end

  before do
    require "racc/static"
  rescue LoadError
    skip "Racc is needed to build parser-state fixtures"
  end

  def with_parser_sources
    Dir.mktmpdir("flexr-racc-context-") do |directory|
      grammar = File.join(directory, "parser.y")
      source = File.join(directory, "lexer.flexr.rb")
      File.write(grammar, grammar_source)
      File.write(source, "require \"flexr\"\nclass RaccContextLexer < Flexr::Lexer\n#{rules}\nend\n")
      yield source, grammar, directory
    end
  end

  def build_parser(grammar, directory)
    parser = File.join(directory, "parser.rb")
    _output, error, status = Open3.capture3(RbConfig.ruby, Gem.bin_path("racc", "racc"), "-o", parser, grammar)
    expect(status).to be_success, error
    parser
  end

  def run_racc_parser(script, backend: :direct, standalone: false)
    with_parser_sources do |source, grammar, directory|
      artifact = File.join(directory, "lexer.rb")
      options = {racc_grammar: grammar, backend: backend, standalone: standalone}
      Flexr::Generator.new(source, output: artifact, options: options).generate
      parser = build_parser(grammar, directory)

      library = File.expand_path("../lib", __dir__)
      runner = "require \"json\"\nload ARGV.fetch(0)\nrequire ARGV.fetch(1)\n#{script}"
      command = [RbConfig.ruby]
      command << "-I#{library}" unless standalone
      environment = standalone ? {"RUBYOPT" => nil, "RUBYLIB" => library} : {}
      output, error, status = Open3.capture3(environment, *command, "-e", runner, artifact, parser)
      expect(status).to be_success, error
      JSON.parse(output)
    end
  end

  %i[table direct].product([false, true]).each do |backend, standalone|
    it "parses binary and negative operands from the same text in #{backend} output with standalone=#{standalone}" do
      outcomes = run_racc_parser(<<~RUBY, backend: backend, standalone: standalone)
        unmasked = Class.new(RaccContextParser) do
          def next_token = @lexer.racc_next_token
        end
        failure = begin
          unmasked.new.parse(RaccContextLexer.new("4-1"))
        rescue Racc::ParseError => error
          error.class.name
        end
        puts JSON.generate([
          RaccContextParser.new.parse(RaccContextLexer.new("12 - -3 + 4-1")),
          RaccContextParser.new.parse(RaccContextLexer.new("-2-2")),
          failure,
          defined?(Racc::GrammarFileParser) ? "grammar parser loaded" : "runtime only"
        ])
      RUBY
      expect(outcomes).to eq([18, -4, "Racc::ParseError", "runtime only"])
    end
  end

  context "with character literal terminals and a nonassociative operator" do
    let(:grammar_source) do
      <<~GRAMMAR
        class RaccContextParser
          token IDENT
          prechigh
            nonassoc '='
          preclow
        rule
          statement : expression ';' { result = val[0] }
          expression
            : expression '=' expression { result = [:assign, val[0], val[2]] }
            | IDENT                     { result = val[0] }
        end
        ---- header
        require "flexr/racc_integration"
        ---- inner
        include Flexr::RaccIntegration

        def parse(lexer)
          @lexer = lexer
          do_parse
        end

        def next_token
          next_token_from(@lexer)
        end
      GRAMMAR
    end

    let(:rules) do
      <<~LEXER
        rule(/[a-z]+/, emit: :IDENT)
        rule("=", emit: :"=")
        rule(";", emit: :";")
      LEXER
    end

    it "returns character terminals as Racc strings and refuses explicit error actions" do
      outcomes = run_racc_parser(<<~RUBY)
        rejected = begin
          RaccContextParser.new.parse(RaccContextLexer.new("a=b=c;"))
        rescue Flexr::LexError => error
          [error.class.name, error.byte_pos]
        end
        puts JSON.generate([RaccContextParser.new.parse(RaccContextLexer.new("a=b;")), rejected])
      RUBY
      expect(outcomes).to eq([["assign", "a", "b"], ["Flexr::LexError", 3]])
    end
  end

  it "reads the current LR state at every token request" do
    outcomes = run_racc_parser(<<~RUBY)
      parser = RaccContextParser.new
      states = []
      parser.define_singleton_method(:next_token) do
        states << racc_parser_state
        super()
      end
      puts JSON.generate([parser.parse(RaccContextLexer.new("1+2")), states.all?(Integer), states.length])
    RUBY
    expect(outcomes).to eq([3, true, 4])
  end

  it "rejects a request for parser state outside a parse" do
    outcomes = run_racc_parser(<<~RUBY)
      outcome = begin
        RaccContextParser.new.racc_parser_state
      rescue RuntimeError => error
        error.message
      end
      puts JSON.generate([outcome])
    RUBY
    expect(outcomes.first).to match(/outside do_parse/)
  end

  it "refuses to combine Lrama and Racc grammars" do
    with_parser_sources do |source, grammar, directory|
      generator = Flexr::Generator.new(source, output: File.join(directory, "lexer.rb"),
                                               options: {racc_grammar: grammar, lrama_grammar: grammar})

      expect { generator.generate }.to raise_error(ArgumentError, /choose one parser grammar/)
    end
  end

  it "refuses parser-state generation with --eval" do
    with_parser_sources do |source, grammar, _directory|
      generator = Flexr::Generator.new(source, eval_mode: true, options: {racc_grammar: grammar})

      expect { generator.generate }.to raise_error(ArgumentError, /--racc-grammar requires static generation/)
    end
  end

  it "refuses to overwrite the grammar when it is also the output path" do
    with_parser_sources do |source, grammar, _directory|
      original = File.binread(grammar)
      generator = Flexr::Generator.new(source, output: grammar, options: {racc_grammar: grammar})

      expect { generator.generate }.to raise_error(ArgumentError, /refusing to overwrite input file/)
      expect(File.binread(grammar)).to eq(original)
    end
  end

  it "reports grammar errors with the grammar path" do
    with_parser_sources do |source, grammar, _directory|
      File.write(grammar, "class Broken\nrule\n  a : 'x\nend\n")
      generator = Flexr::Generator.new(source, options: {racc_grammar: grammar})

      expect { generator.generate }.to raise_error(Flexr::CompileError) { |error|
        expect(error.message).to start_with("cannot build Racc parser states:")
        expect(error.filename).to eq(grammar)
      }
    end
  end

  it "rejects terminals converted to values other than Symbol and String literals" do
    with_parser_sources do |source, grammar, _directory|
      File.write(grammar, <<~GRAMMAR)
        class Converted
          token INTEGER
          convert
            INTEGER 'Integer'
          end
        rule
          value : INTEGER
        end
      GRAMMAR
      generator = Flexr::Generator.new(source, options: {racc_grammar: grammar})

      expect { generator.generate }.to raise_error(Flexr::CompileError, /INTEGER converts to Integer/)
    end
  end

  it "exposes terminal rows and viable prefixes for each Racc state" do
    with_parser_sources do |_source, grammar, _directory|
      require "flexr/grammar/racc"
      rows, paths = Flexr::Grammar::Racc.read_with_paths(grammar)

      expect(rows.length).to eq(paths.length)
      expect(rows.first).to eq([:INTEGER])
      expect(paths.first).to eq([])
      after_operand = paths.index(["expression"])
      expect(rows.fetch(after_operand)).to contain_exactly(:PLUS, :MINUS)
      expect(paths).to include(nil)
      expect(paths.compact).not_to include(["INTEGER"])
      expect(Flexr::Grammar::Racc.read(grammar)).to eq(rows)
    end
  end
end
