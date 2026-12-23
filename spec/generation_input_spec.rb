# frozen_string_literal: true

require "open3"

RSpec.describe "rule file generation" do
  it "rejects Ruby input before executing code or replacing the destination" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr.rb")
      output = File.join(directory, "lexer.rb")
      File.write(path, 'raise "executed"; class Lexer < Flexr::Lexer; rule(/a/, emit: :A); end')
      File.write(output, "existing")
      [false, true].each do |eval_mode|
        expect { Flexr::Generator.new(path, output: output, eval_mode: eval_mode).generate }
          .to raise_error(ArgumentError, /\.flexr.*\.l.*\.lex/)
      end
      expect(File.read(output)).to eq("existing")
    end
  end

  it "builds and runs ordinary rules without a Ruby parser or executing the footer during generation" do
    script = <<~'SCRIPT'
      module Guard
        def require(name)
          abort name if name.to_s.match?(%r{\A(?:prism|parser|ripper|syntrix)(?:/|\z)})
          super
        end
      end
      Kernel.prepend(Guard)
      require "flexr"
      output = "#{ARGV.first}.rb"
      Flexr::Generator.new(ARGV.first, output: output).generate
      abort "evaluated helper" if defined?(::Words)
      load_scope = Module.new
      load output, load_scope
      abort "wrong output" unless load_scope::Words.new("cat 12").tokens == [[:WORD,"CAT"],[:INT,12]]
    SCRIPT
    Dir.mktmpdir do |directory|
      path = File.join(directory, "words.flexr")
      File.write(path, <<~RULES)
        %backend direct
        %emits WORD INT
        %%
        [a-z]+   emit(:WORD, text.upcase)
        [ ]+     skip
        [0-9]+   emit :INT, text.to_i
        %%
        class Words < Flexr::Lexer
        end
      RULES
      _, error, status = Open3.capture3({"RUBYOPT" => nil}, RbConfig.ruby, "--disable-gems", "-Ilib", "-e", script, path)
      expect(status).to be_success, error
    end
  end
end

RSpec.describe Flexr::Source::RuleFile do
  it "preserves Ruby string escapes in an emitted symbol" do
    source = <<~'RULES'
      %%
      a  emit :"\x41"
      %%
      class Escaped < Flexr::Lexer
      end
    RULES
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("escaped.flexr", source))
    expect(scope::Escaped.new("a").tokens).to eq([[:A, "a"]])
  end

  it "rejects a second EOF action in the same state" do
    source = <<~RULES
      %x other
      %%
      <<EOF>>  emit :DONE
      <other><<EOF>>  emit :OTHER
      <<EOF>>  emit :AGAIN
      %%
      class Done < Flexr::Lexer
      end
    RULES
    expect { Flexr::Source.read("eof.flexr", source) }
      .to raise_error(Flexr::CompileError, /eof.flexr:5: duplicate EOF/)
  end
end

RSpec.describe "Ruby source transformations" do
  it "loads runtime Ruby in separate namespaces and cleans up on failure" do
    first = Flexr::Source.load_ruby("class ScopedLexer < Flexr::Lexer; end")
    second = Flexr::Source.load_ruby("class ScopedLexer < Flexr::Lexer; end")
    expect(first::ScopedLexer).not_to equal(second::ScopedLexer)
    expect(Object.const_defined?(:ScopedLexer, false)).to be(false)
    Dir.mktmpdir do |directory|
      expect { Flexr::Source.load_ruby("raise 'failed'", directory: directory) }.to raise_error("failed")
      expect(Dir.children(directory)).to be_empty
    end
  end

  it "reports when relative imports require a writable spec directory" do
    require "tempfile"
    allow(Tempfile).to receive(:create).and_raise(Errno::EROFS)
    expect { Flexr::Source.load_lexer('require_relative "tokens"', "Lexer", path: "words.flexr") }
      .to raise_error(Flexr::CompileError, /temporary Ruby file.*writable/)
  end

  it "isolates the runtime and preserves literals and DATA without Ripper" do
    script = <<~'SCRIPT'
      module Guard
        def require(name)
          abort name if name.to_s.match?(%r{\A(?:prism|parser|ripper)(?:/|\z)})
          super
        end
      end
      Kernel.prepend(Guard)
      require "flexr"
      options = {standalone: true, isolate_runtime: true, target_ruby: "3.0"}
      output = "#{ARGV.first}.rb"
      generated = Flexr::Generator.new(ARGV.first, output: output, options: options).generate
      abort "lost data" unless generated.end_with?("__END__\n::Flexr::Lexer\n")
      load output
      abort "namespace" unless FlexrExample::Words.superclass == FlexrExample::WordsRuntime::Lexer
      abort "wrong lexer" unless FlexrExample::Words::TYPE == FlexrExample::Words.superclass
      abort "literal changed" unless FlexrExample::Words.new("a").tokens == [[:A, "::Flexr::Lexer"]]
    SCRIPT
    Dir.mktmpdir do |directory|
      path = File.join(directory, "words.flexr")
      File.write(path, <<~RULES)
        %%
        a  emit :A, NOTE
        %%
        module FlexrExample
          class Words < Flexr::Lexer
            TYPE = ::Flexr::Lexer
            NOTE = "::Flexr::Lexer"
          end
        end
        __END__
        ::Flexr::Lexer
      RULES
      require "syntrix"
      syntrix = File.dirname($LOADED_FEATURES.find { |file| file.end_with?("/syntrix.rb") })
      env = {"BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil}
      _, error, status = Open3.capture3(env, RbConfig.ruby, "--disable-gems", "-Ilib", "-I#{syntrix}", "-e", script, path)
      expect(status).to be_success, error
    end
  end
end
