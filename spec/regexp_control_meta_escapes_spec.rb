# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"

RSpec.describe "regexp control and meta escapes" do
  prefixes = ['\c', '\C-', '\M-', '\M-\c', '\M-\C-', '\c\M-', '\C-\M-', '\C', '\M', '\c\c', '\C-\c', '\M-\M-']
  targets = (0x20..0x7e).map(&:chr) + [
    '\\\\', '\n', '\t', '\r', '\f', '\v', '\a', '\e', '\x41', '\x4', '\xff', '\x', '\xg', '\101', '\0', '\07',
    '\377', '\777', '\8', '\d', 'A', '\b', '\-', '\\', ""
  ]
  contexts = ["%s", "[%s]", "[^%s]", '[\x00-%s]', "%s{2}", "a%sb", "(%s)|c"]
  sources = prefixes.product(targets, contexts).map { |prefix, target, context| format(context, prefix + target) }
  binary_inputs = (0..255).map { |byte| [byte].pack("C") }
  binary_inputs += binary_inputs.flat_map { |input| [input * 2, "a#{input}".b, "a#{input}b".b] }
  binary_inputs += ["c", "a]b", "\x01]"].map(&:b)
  utf8_inputs = (0..127).map(&:chr) + ["é", "É", "€", "ā", "ée", "c", "a]b", "\u0001]"]
  utf8_inputs += (0..127).flat_map { |codepoint| [codepoint.chr * 2, "a#{codepoint.chr}", "a#{codepoint.chr}b"] }

  def ruby_regexp(source, options)
    Regexp.new(source, options)
  rescue RegexpError => e
    e
  end

  def flexr_matches(regexp, encoding, inputs)
    dfa = Flexr.compile_pattern(regexp, encoding: encoding)
    inputs.select { |input| dfa.accept?(input) }
  end

  def ruby_matches(regexp, inputs)
    inputs.grep(Regexp.new("\\A(?:#{regexp.source})\\z", regexp.options))
  end

  def single_ractor_recompilation_changes(sources, options, inputs)
    payload = JSON.generate(sources: sources, options: options, subjects: inputs.select(&:ascii_only?).uniq)
    output, errors, status = Open3.capture3(RbConfig.ruby, "-rjson", "-e", <<~'RUBY', stdin_data: payload)
      $VERBOSE = nil
      request = JSON.parse($stdin.read)
      subjects = request.fetch("subjects").map { |subject| subject.force_encoding(Encoding::US_ASCII) }
      changed = request.fetch("sources").each_with_object({}) do |source, result|
        regexp = Regexp.new("\\A(?:#{source})\\z", request.fetch("options"))
        next if regexp.fixed_encoding?

        before = subjects.map { |subject| regexp.match?(subject) }
        regexp.match?("é")
        after = subjects.map { |subject| regexp.match?(subject) }
        result[source] = [before, after] if before != after
      rescue RegexpError
        next
      end
      puts JSON.generate(changed)
    RUBY
    expect(status).to be_success, errors
    JSON.parse(output)
  end

  # Ruby 4.1 keeps the first reading, but the lexer may still run on a Ruby that does not.
  def ambiguous_control_sources(sources, options, inputs)
    return single_ractor_recompilation_changes(sources, options, inputs) if RUBY_VERSION < "4.1"

    ambiguous = sources.grep(/\\(?:c|C-)(?:\?|\\[0-7x])/).select do |source|
      regexp = ruby_regexp(source, options)
      regexp.is_a?(Regexp) && !regexp.fixed_encoding?
    end
    ambiguous.to_h { |source| [source, nil] }
  end

  {
    "UTF-8" => [0, Encoding::UTF_8, utf8_inputs],
    "binary" => [Regexp::NOENCODING, Encoding::BINARY, binary_inputs]
  }.each do |label, (options, encoding, inputs)|
    it "matches and rejects exactly as Regexp.new does in #{label} sources, inside and outside classes" do
      ambiguous_sources = ambiguous_control_sources(sources, options, inputs)
      counts = Hash.new(0)
      sources.each do |source|
        regexp = ruby_regexp(source, options)
        parse = lambda do
          parser_options = regexp.is_a?(Regexp) ? regexp.options : options
          Flexr::Regexp::Parser.new(source, options: parser_options, encoding: encoding).parse
        end
        if regexp.is_a?(RegexpError)
          expect(&parse).to raise_error(Flexr::CompileError) { |error|
            expect(error.diagnostic.code).to eq("FLEXR-E001"), "#{source.inspect}: #{error.message}"
          }
          counts[:invalid] += 1
        elsif ambiguous_sources.key?(source)
          expect(&parse).to raise_error(Flexr::UnsupportedRegexpError) { |error|
            expect(error.diagnostic.code).to eq("FLEXR-E014")
            expect(error.diagnostic.help).to include('rule(/\x7F/)', "keep the action")
          }
          counts[:ambiguous] += 1
        else
          expect(&parse).not_to raise_error, source.inspect
          expect(flexr_matches(regexp, encoding, inputs))
            .to eq(ruby_matches(regexp, inputs)), "#{label} #{source.inspect}"
          counts[:compared] += 1
        end
      end
      expect(counts.values_at(:invalid, :ambiguous, :compared)).to all(be > 100)
    end
  end

  it "keeps Ruby's preprocessed control byte when the regexp has a fixed encoding" do
    { 'é|\c?' => [0, ["\x1f", "é"]],'\c\x41|\M-a' => [Regexp::NOENCODING, ["\x01", "\xe1"].map(&:b)],
      '[\C-?\xff]' => [Regexp::NOENCODING, ["\x1f", "\xff"].map(&:b)] }.each do |source, (options, expected)|
      regexp = Regexp.new(source, options)
      encoding = regexp.encoding == Encoding::BINARY ? Encoding::BINARY : Encoding::UTF_8
      inputs = encoding == Encoding::BINARY ? binary_inputs : utf8_inputs
      expect(regexp.fixed_encoding?).to be(true)
      expect(ruby_matches(regexp, inputs)).to eq(expected)
      expect(flexr_matches(regexp, encoding, inputs)).to eq(expected)
    end
  end

  it "reads the escaped character before extended-mode spacing and comments" do
    ['(?x)\c ', '(?x)\c#', '(?x)\C- a', '(?x)[\c ]', '(?x) \M- ', '(?x)\M-\c#'].each do |source|
      regexp = Regexp.new(source, Regexp::NOENCODING)
      expect(flexr_matches(regexp, Encoding::BINARY, binary_inputs)).to eq(ruby_matches(regexp, binary_inputs)), source
    end
  end

  it "combines meta bytes with neighboring escaped bytes into UTF-8 characters, including case folding" do
    sources = ['\M-C\M-)', '\xC3\M-)', '\M-C\xA9', '\M-C\251', '[\M-C\M-)]', '\M-b\M-\C-B\M-,', '(?i)\M-C\M-)',
               '[\M-C\M-)-\M-C\M-?]', '\M-C\M-)\cA', '\xC3\c\M-)']
    sources.each do |source|
      regexp = Regexp.new(source)
      expect(flexr_matches(regexp, Encoding::UTF_8, utf8_inputs)).to eq(ruby_matches(regexp, utf8_inputs)), source
    end
    ['\M-C', '\M-C\cA', '\M-C\M-C', '\xC3\c)', '\M-C)', '\M-C\n'].each do |source|
      expect { Regexp.new(source) }.to raise_error(RegexpError)
      expect { Flexr::Regexp::Parser.new(source).parse }.to raise_error(Flexr::CompileError) { |error|
        expect(error.diagnostic.code).to eq("FLEXR-E001")
      }
    end
  end

  it "reports Ruby's reason for malformed control and meta escapes" do
    {
      '\c' => "too short control escape",
      '\C' => "too short control escape",
      '\C-' => "too short control escape",
      '\C-é' => "too short control escape",
      '\M' => "too short meta escape",
      '\M-' => "too short meta escape",
      '\M-é' => "too short meta escape",
      '\c\cA' => "duplicate control escape",
      '\M-\M-a' => "duplicate meta escape",
      '\c\\' => "too short escape sequence",
      '\c\d' => "unexpected escape sequence",
      '\c\x' => "invalid hex escape",
      '\M-a' => "too short escaped multibyte character",
      '\M-\cA' => "invalid multibyte escape"
    }.each do |source, reason|
      expect { Regexp.new(source) }.to raise_error(RegexpError, /\A#{Regexp.escape(reason)}:/)
      expect { Flexr::Regexp::Parser.new(source).parse }.to raise_error(Flexr::CompileError) { |error|
        expect([error.diagnostic.code, error.message]).to eq(["FLEXR-E001", reason]), source
      }
    end
  end

  it "keeps source byte offsets and capture positions after the escaped character" do
    ast = Flexr::Regexp::Parser.new('é\cA\M-C\M-)\C-\\\\z').parse
    expect(ast.children.map(&:loc)).to eq([0...2, 2...5, 5...13, 13...18, 18...19])

    offsets = []
    Flexr::Regexp::Parser.new('\c((a)\C-)(b)', capture_offsets: offsets).parse
    expect(offsets).to eq([3, 10])

    expect { Flexr::Regexp::Parser.new('(\c))').parse }.not_to raise_error
    klass = Flexr::Regexp::Parser.new('[\c]]').parse
    expect([klass.ranges, klass.loc]).to eq([[[0x1d, 0x1d]], 0...5])
  end

  it "matches Ruby's literal \\c? and rejects the ambiguous escape reaching Regexp.new in each mode" do
    expect(/\c?/.source).to eq('\x7F')
    expect(flexr_matches(/\c?/, Encoding::UTF_8, utf8_inputs)).to eq(["\x7f"])
    ambiguous = single_ractor_recompilation_changes(['\c?'], 0, ["\x1f", "\x7f"])
    expect(ambiguous).to eq(RUBY_VERSION < "4.1" ? { '\c?' => [[true, false], [false, true]] } : {})

    expect_e014 = lambda do |&block|
      expect(&block).to raise_error(Flexr::UnsupportedRegexpError) { |error|
        expect(error.diagnostic.code).to eq("FLEXR-E014")
        expect(error.diagnostic.help).to include('rule(/\x7F/)', "keep the action")
      }
    end
    expect_e014.call { Class.new(Flexr::Lexer) { rule(Regexp.new('\c?'), emit: :DEL) }.new("\x7f").tokens }
    Dir.mktmpdir("flexr-control-question-") do |directory|
      path = File.join(directory, "lexer.flexr")
      File.binwrite(path, <<~'RUBY')
        %%
        \c?  emit :DEL
        %%
        class ControlQuestionLexer < Flexr::Lexer
        end
      RUBY
      [{}, { standalone: true }].each do |options|
        expect_e014.call { Flexr::Generator.new(path, options: options).generate }
      end
    end
  end

  [
    [
      "UTF-8",
      "",
      <<~'RULES',
        \C-_  emit :UNIT_SEPARATOR
        \x7F  emit :LITERAL_CONTROL_QUESTION
        [\cA-\C-c]+  emit :CONTROLS
        \M-C\M-)  emit :E_ACUTE
        x\c\\  emit :FILE_SEPARATOR
        (?m:.)  emit :OTHER
      RULES
      "\x1f\x7f\x01\x02\x03\x04éx\x1c".b
    ],
    [
      "binary",
      "%encoding BINARY\n",
      <<~'RULES',
        \M-a\c\M-b  emit :META_PAIR
        \C-\M-?  emit :META_UNIT_SEPARATOR
        [\M-\C-@-\M-\C-_]+  emit :META_CONTROLS
        (?m:.)  emit :OTHER
      RULES
      "\xe1\x82\x80\x9f\x81\xe1\x9f\xff".b
    ]
  ].each do |label, magic, rules, input|
    it "gives the same #{label} tokens and locations at runtime, generated, and standalone" do
      expected = {
        "UTF-8" => [["UNIT_SEPARATOR", "\x1f", 0, 1], ["LITERAL_CONTROL_QUESTION", "\x7f", 1, 2],
                    ["CONTROLS", "\x01\x02\x03", 2, 5], ["OTHER", "\x04", 5, 6], ["E_ACUTE", "é", 6, 8],
                    ["FILE_SEPARATOR", "x\x1c", 8, 10]],
        "binary" => [["META_PAIR", "\xe1\x82".b, 0, 2], ["META_CONTROLS", "\x80\x9f\x81".b, 2, 5],
                     ["OTHER", "\xe1".b, 5, 6], ["META_UNIT_SEPARATOR", "\x9f".b, 6, 7], ["OTHER", "\xff".b, 7, 8]]
      }.fetch(label)
      expect(mode_tokens(magic, rules, input)).to eq(Array.new(3, expected))
    end
  end

  def mode_tokens(magic, rules, input)
    Dir.mktmpdir("flexr-control-meta-") do |directory|
      path = File.join(directory, "lexer.flexr")
      generated = File.join(directory, "lexer.generated.rb")
      standalone = File.join(directory, "lexer.standalone.rb")
      File.binwrite(path, "#{magic}%token_kind struct\n%%\n#{rules}%%\nclass ControlMetaLexer < Flexr::Lexer\nend\n")
      Flexr::Generator.new(path, output: generated).generate
      Flexr::Generator.new(path, output: standalone, options: { standalone: true }).generate
      runner = <<~RUNNER
        require "json"
        require "stringio"
        load ARGV.first
        STDIN.binmode
        tokens = ControlMetaLexer.new(StringIO.new(STDIN.read), chunk_size: 1).tokens.map do |token|
          [token.type, token.value.b.bytes, token.location.byte_begin, token.location.byte_end]
        end
        puts JSON.generate(tokens)
      RUNNER
      [runtime_file(path), generated, standalone].map do |file|
        command = [RbConfig.ruby]
        command << "-Ilib" unless file == standalone
        stdout, stderr, status = Open3.capture3(*command, "-e", runner, file, stdin_data: input, binmode: true)
        expect(status).to be_success, stderr
        JSON.parse(stdout).map do |type, bytes, first, last|
          value = bytes.pack("C*")
          value.force_encoding(Encoding::UTF_8) if magic.empty?
          [type, value, first, last]
        end
      end
    end
  end
end
