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
      File.binwrite(spec, source)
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

  it "tries only the binary rules that can start with the next byte" do
    exact = [
      /[a-c]x/n, /[^\x00-\x7f]!/n, /(?:d|e)f/n, /g?h/n, /i*j/n, /k{0}l/n, /(?:m{0,2}|n)o/n, /(?:m?n)?p/n, /(?:n|z?)y/n,
      /\xf0\xf1/n, /(?<name>q)r/n, /s+[r-t]u/n, /==/n, /\x00[\x00-\xff]/n, /[\xfe\xff]a/n, /(?:r{1,2}){2}v/n
    ]
    anywhere = [/(?i:w)w/n, /k/i, /(?m:.)/n] # The first two may also match other characters in other encodings.
    rules = exact + anywhere
    rows = rules.each_with_index.map { |rule, index| "#{rule.casefold? ? '(?i:k)' : rule.source}  emit(:T#{index})" }
    artifact = generate("%encoding BINARY\n%%\n#{rows.join("\n")}\n%%\nclass DispatchLexer < Flexr::Lexer\nend\n")
    lexer = Flexr::Source.load_ruby(artifact)::DispatchLexer
    tried = []
    allow_any_instance_of(StringScanner).to receive(:skip).and_wrap_original do |original, regexp|
      tried << regexp.source
      original.call(regexp)
    end
    tails = ["", "x", "!", "f", "h", "j", "l", "o", "p", "y", "r", "su", "ru", "=", "a", "w", "no", "np", "rrv", "\xf1"].map(&:b)
    256.times do |byte|
      inputs = tails.map { |tail| byte.chr.b + tail }
      inputs.each do |input|
        index = rules.index { |rule| rule.match?(input) && rule.match(input).begin(0).zero? }
        tried.clear
        expect([input, lexer.new(input).next_token]).to eq([input, [:"T#{index}", input[/\A#{rules[index]}/n]]])
      end
      tried.clear
      lexer.new(byte.chr.b).next_token
      possible = exact.select { |rule| inputs.any? { |input| input.match?(/\A#{rule}/n) } }.map(&:source)
      expect([byte, tried & exact.map(&:source)]).to eq([byte, possible])
    end
  end

  def lexer_source(rules, directives = "")
    "#{directives}\n%%\n#{rules}\n%%\nmodule Scope\n  class SmallLexer < Flexr::Lexer\n  end\nend\n"
  end

  it "names what it does not support" do
    filters = "does not support channels, priority, emits or token filters"
    plain = "requires plain StringScanner rules and array tokens"
    control = "requires a parameterless Ruby action without nonlocal control flow or reserved names"
    {
      "a [channel: :x] emit :A" => filters, "a [priority: 1] emit :A" => filters, "a [emits: [:A]] helper" => filters,
      "a [after_token: [:A]] emit :A" => filters, "a [not_after_token: [:A]] emit :A" => filters,
      "a reject!" => plain, "a push_input 'x'" => plain, "a delegate(:X, Other)" => plain,
      "a next" => control, "a foo; return 1" => control, "a yield" => control, "a |x| p x" => control, "a __flexr_state" => control
    }.each do |rule, reason|
      source = lexer_source("b skip\n#{rule}")
      expect { generate(source) }.to raise_error(Flexr::CompileError, "--ruby-regexp #{reason}") do |error|
        expect(error.diagnostic.code).to eq("FLEXR-E018")
        expect(source[Range.new(*error.diagnostic.location, true)]).to eq(rule) if [filters, control].include?(reason)
      end
    end
    expect { generate(lexer_source("a skip", "%shortest initial")) }
      .to raise_error(Flexr::CompileError, "--ruby-regexp does not support %shortest")
    expect(generate(lexer_source("a self.next; obj.yield; x = :return"))).to include("self.next; obj.yield; x = :return")
  end

  it "runs without the gem when the Ruby section requires flexr" do
    source = lexer_source("[a-z]+ emit :A").sub("module Scope", <<~RUBY.chomp)
      # é
      require "flexr"
      require('flexr') # again
      require "set"
      NOTE = 'require "flexr"'
      module Scope
    RUBY
    [true, false].each do |ruby_regexp|
      artifact = generate(source, ruby_regexp: ruby_regexp)
      result = Dir.mktmpdir do |directory|
        path = File.join(directory, "lexer.rb")
        File.binwrite(path, "#{artifact}\np [NOTE, Scope::SmallLexer.new('ab').tokens]")
        Open3.capture3({ "RUBYOPT" => nil, "RUBYLIB" => nil }, RbConfig.ruby, "--disable-gems", path)
      end
      expect(result).to match(["#{['require "flexr"', [[:A, 'ab']]].inspect}\n", "", be_success])
      expect(artifact).to include(%(\nrequire "set"\n))
    end
  end

  it "writes the rules of each state as indented Ruby" do
    artifact = generate(lexer_source(<<~'FLEXR', "%s OPEN\n%x ONLY"))
      a             emit :A
      <OPEN>"x\ny"  emit :B, "q"
      <OPEN,initial>(?<n>c) skip
      <ONLY>d       skip
      <<EOF>>       emit :E
    FLEXR
    states = artifact[/^ +when :initial\n.*?(?=^ +end\n +unless )/m]
    expect(states).to eq(<<~RUBY.gsub(/^(?=.)/, " " * 12))
      when :initial
        if (@__flexr_size = __flexr_scanner.skip(/a/))
          @__flexr_position = @__flexr_start + @__flexr_size
          emit(:A)
          true
        elsif (@__flexr_size = __flexr_scanner.skip(/(?<n>c)/))
          @__flexr_position = @__flexr_start + @__flexr_size
          @__flexr_capture_names = ["n"]
          begin
          ensure
            @__flexr_capture_names = @__flexr_captures = nil
          end
          true
        else
          false
        end
      when :OPEN
        if (@__flexr_size = __flexr_scanner.skip(/a/))
          @__flexr_position = @__flexr_start + @__flexr_size
          emit(:A)
          true
        elsif (@__flexr_size = __flexr_scanner.skip(/x\\ny/))
          @__flexr_position = @__flexr_start + @__flexr_size
          nil.tap do
            emit :B, "q"
          end
          true
        elsif (@__flexr_size = __flexr_scanner.skip(/(?<n>c)/))
          @__flexr_position = @__flexr_start + @__flexr_size
          @__flexr_capture_names = ["n"]
          begin
          ensure
            @__flexr_capture_names = @__flexr_captures = nil
          end
          true
        else
          false
        end
      when :ONLY
        if (@__flexr_size = __flexr_scanner.skip(/d/))
          @__flexr_position = @__flexr_start + @__flexr_size
          true
        else
          false
        end
    RUBY
    expect(artifact[/^ +def __flexr_eof.*?(?=^    end\))/m]).to eq(<<~RUBY.gsub(/^(?=.)/, " " * 6))
      def __flexr_eof(state)
        case state
        when :initial
          nil.tap do
            emit :E
          end
        end
      end
    RUBY
    expect(artifact).to include(%(raise LoadError, "flexr requires Ruby 3.4 or newer" if RUBY_VERSION < "3.4"\nrequire "strscan"\n))
    expect(artifact).not_to include('require "flexr"')
    expect(artifact.lines.grep(/\A[^ #\n]/)).to eq(
      ["raise LoadError, \"flexr requires Ruby 3.4 or newer\" if RUBY_VERSION < \"3.4\"\n", "require \"strscan\"\n", "module Scope\n", "end\n"]
    )
  end

  it "keeps the byte branches of binary rules indented" do
    artifact = generate(lexer_source("a skip\n[ab] skip\n(?m:.)|c skip", "%encoding BINARY"))
    expect(artifact[/^ +when :initial\n.*?(?=^ +end\n +unless )/m]).to eq(<<~RUBY.gsub(/^(?=.)/, " " * 12))
      when :initial
        case __flexr_byte
        when 97
          if (@__flexr_size = __flexr_scanner.skip(/a/n))
            @__flexr_position = @__flexr_start + @__flexr_size
            true
          elsif (@__flexr_size = __flexr_scanner.skip(/[ab]/n))
            @__flexr_position = @__flexr_start + @__flexr_size
            true
          else
            false
          end
        when 98
          if (@__flexr_size = __flexr_scanner.skip(/[ab]/n))
            @__flexr_position = @__flexr_start + @__flexr_size
            true
          else
            false
          end
        else
          false
        end || if (@__flexr_size = __flexr_scanner.skip(/(?m:.)|c/n))
          @__flexr_position = @__flexr_start + @__flexr_size
          true
        else
          false
        end
    RUBY
  end
end
