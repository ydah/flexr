# frozen_string_literal: true

require "open3"
require "tmpdir"

RSpec.describe "standalone Ruby regexp generation" do
  it "scans in source order with Ruby lookahead, named captures, state transitions and EOF actions" do
    Dir.mktmpdir do |directory|
      spec = File.join(directory, "ordered.lex")
      artifact = File.join(directory, "ordered.rb")
      File.write(spec, <<~FLEXR)
        %encoding BINARY
        %x INNER

        %%
        "a"          emit(:SHORT, text)
        "ab"         emit(:LONG, text)
        "h"/":"      emit(:HEAD, text)
        ":"          skip
        ">"          begin_state(:INNER)
        (?m:.)       :ignore
        <INNER>(?<label>[a-z]+) emit(:LABEL, captures[:label])
        <INNER>"!"              less(0); begin_state(:initial)
        <INNER><<EOF>>          emit(:FINISH, text)

        %%
        class OrderedLexer < Flexr::Lexer
        end
      FLEXR
      output, stderr, status = Open3.capture3(RbConfig.ruby, "-Ilib", "exe/flexr", spec,
                                             "--standalone", "--ruby-regexp", "--target-ruby", "2.5", "-o", artifact)
      expect(status.success?).to be(true), "#{output}\n#{stderr}"

      environment = { "BUNDLER_SETUP" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil }
      stdout, stderr, status = Open3.capture3(environment, RbConfig.ruby, "--disable-gems", "-r", artifact, "-e", <<~SCRIPT)
        lexer = OrderedLexer.new("abh:>word!a>")
        p lexer.tokens
        p lexer.next_token
      SCRIPT
      expect(status.success?).to be(true), stderr
      expect(stdout.lines).to eq(["[[:SHORT, \"a\"], [:HEAD, \"h\"], [:LABEL, \"word\"], [:SHORT, \"a\"], [:FINISH, \"\"]]\n", "nil\n"])
    end
  end
end

RSpec.describe Flexr::Generator, "--ruby-regexp" do
  def generate(source, **options)
    Dir.mktmpdir do |directory|
      spec = File.join(directory, "ordered.flexr")
      File.write(spec, source)
      described_class.new(spec, options: {standalone: true, ruby_regexp: true, **options}).generate
    end
  end

  def run(artifact, script)
    Open3.capture3(RbConfig.ruby, "--disable-gems", "-e", "#{artifact}\n#{script}")
  end

  it "loads rules without EOF actions and diagnoses an unmatched byte" do
    artifact = generate(<<~FLEXR)
      %%
      "." emit(:DOT, text)
      %%
      class PlainLexer < Flexr::Lexer
      end
    FLEXR
    stdout, stderr, status = run(artifact, <<~SCRIPT)
      lexer = PlainLexer.new(".", filename: "plain")
      p lexer.tokens
      p lexer.text
      PlainLexer.new("x", filename: "plain").next_token
    SCRIPT
    expect(stdout.lines).to eq(["[[:DOT, \".\"]]\n", "\".\"\n"])
    expect(status.success?).to be(false)
    expect(stderr).to include("plain:byte 0: no lexer rule matched")
  end

  it "raises on repeated zero-byte state transitions" do
    artifact = generate(<<~FLEXR)
      %x INNER
      %%
      "x"          less(0); begin_state(:INNER)
      <INNER>"x"   less(0); begin_state(:initial)
      %%
      class CyclingLexer < Flexr::Lexer
      end
    FLEXR
    _stdout, stderr, status = run(artifact, <<~SCRIPT)
      require "timeout"
      Timeout.timeout(1) { CyclingLexer.new("x").next_token }
    SCRIPT
    expect(status.success?).to be(false)
    expect(stderr).to include("lexer did not advance at byte 0")
  end

  it "rejects captures in slash context and unsupported declarations" do
    spec = <<~FLEXR
      %%
      "x"/(?<trailer>y) emit(:X, text)
      %%
      class ContextLexer < Flexr::Lexer
      end
    FLEXR
    expect { generate(spec) }.to raise_error(Flexr::CompileError, /trailing context cannot capture/)
    unsupported = spec.sub('"x"/(?<trailer>y)', '"x"').prepend("%backend table\n")
    expect { generate(unsupported) }.to raise_error(Flexr::CompileError, /does not support backend/)
  end

  it "preserves order across scoped case-insensitive, byte, and catch-all rules" do
    artifact = generate(<<~FLEXR)
      %encoding BINARY
      %%
      (?i:a)       emit(:FOLD)
      "A"          emit(:OTHER)
      (?m:.)       emit(:FALLBACK)
      %%
      class BinaryLexer < Flexr::Lexer
      end
    FLEXR
    stdout, stderr, status = run(artifact, <<~'SCRIPT')
      p BinaryLexer.new("A\xff".b).tokens
    SCRIPT
    expect(status.success?).to be(true), stderr
    expect(stdout).to eq("[[:FOLD, \"A\"], [:FALLBACK, \"\\xFF\"]]\n")
  end

  it "preserves binary trailing context and rejects patterns fixed to a different encoding" do
    spec = <<~'FLEXR'
      %encoding BINARY
      %%
      "b"/\xff  emit(:TRAIL)
      \xff      emit(:RAW)
      %%
      class TrailingLexer < Flexr::Lexer
      end
    FLEXR
    artifact = generate(spec)
    stdout, stderr, status = run(artifact, <<~'SCRIPT')
      p TrailingLexer.new("b\xff".b).tokens
    SCRIPT
    expect(status.success?).to be(true), stderr
    expect(stdout).to eq("[[:TRAIL, \"b\"], [:RAW, \"\\xFF\"]]\n")
    incompatible = spec.sub("\\xff      emit") { "(?i:\\u{017f})  emit" }
    expect { generate(incompatible) }.to raise_error(Flexr::CompileError, /encoding|ASCII-8BIT/)
  end

  it "scopes local variables to their own action" do
    artifact = generate(<<~FLEXR)
      %%
      "x" word = text.upcase; emit(:WORD, word)
      "y" emit(:HELPER, word)
      %%
      class LocalLexer < Flexr::Lexer
        def word
          :helper
        end
      end
    FLEXR
    stdout, stderr, status = run(artifact, <<~SCRIPT)
      p LocalLexer.new("xy").tokens
    SCRIPT
    expect(status.success?).to be(true), stderr
    expect(stdout).to eq("[[:WORD, \"X\"], [:HELPER, :helper]]\n")
  end

  it "reports source locations for multiline action content" do
    spec = <<~FLEXR
      %%
      "x"  emit(:WORD, <<~WORD)
      %%
      class MultilineLexer < Flexr::Lexer
      end
    FLEXR
    expect { generate(spec) }.to raise_error(Flexr::CompileError, /single-line Ruby action/) do |error|
      expect(error.diagnostic.location).not_to be_nil
    end
  end

  it "keeps strings and comments containing control-flow words inside actions" do
    artifact = generate(<<~FLEXR)
      %%
      x  emit :WORD, "next <<VALUE" # return this literal
      %%
      class LiteralLexer < Flexr::Lexer
      end
    FLEXR
    stdout, stderr, status = run(artifact, 'p LiteralLexer.new("x").tokens')
    expect(status).to be_success, stderr
    expect(stdout.chomp).to eq([[:WORD, "next <<VALUE"]].inspect)
  end

  it "rejects patterns that are not Ruby regular expressions" do
    spec = <<~FLEXR
      %%
      (?<=a+)b  emit :B
      %%
      class LookbehindLexer < Flexr::Lexer
      end
    FLEXR
    expect { generate(spec) }.to raise_error(Flexr::CompileError, /look-behind|Ruby regexp/)
  end

  it "keeps literal interpolation markers and physical newlines in generated regexps" do
    artifact = generate(<<~'FLEXR')
      %%
      a#{1+1} emit(:INTERPOLATION, text)
      "a2" emit(:LITERAL, "RUBY_REGEXP_EOF")
      "a\nb" emit(:NEWLINE, text)
      %%
      class LiteralRegexpLexer < Flexr::Lexer
      end
    FLEXR
    stdout, stderr, status = run(artifact, <<~'SCRIPT')
      p LiteralRegexpLexer.new('a#{11}a2' + "a\nb").tokens
    SCRIPT
    expect(status.success?).to be(true), stderr
    expect(stdout.chomp).to eq([[:INTERPOLATION, "a\#{11}"], [:LITERAL, "RUBY_REGEXP_EOF"], [:NEWLINE, "a\nb"]].inspect)
  end
end
