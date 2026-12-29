# frozen_string_literal: true

require "stringio"

RSpec.describe "runtime lexical error continuations" do
  it "reports matchable bytes at the mismatch and keeps the recovery position" do
    lexer = Class.new(Flexr::Lexer) { rule(/ab[cd]/, emit: :WORD) }

    expect { lexer.new("ab!").next_token }.to raise_error(Flexr::LexError) do |error|
      expect(error).to have_attributes(byte_pos: 0, text: "a", message: 'unexpected byte "a"')
      expect(error).to have_attributes(continuation: have_attributes(
        byte_pos: 2, expected_bytes: [0x63..0x64], suffix: "c", eof: false
      ))
      expect(error.diagnostic).to have_attributes(
        location: [2, 3], message: 'unexpected input "!"', help: 'complete the matched prefix with "c"'
      )
    end
    expect(lexer.new("abc").next_token).to eq([:WORD, "abc"])
  end

  it "gives the next bytes and the shortest suffix that a search with Ruby regexps finds" do
    alphabet = %W[a b \n]
    texts = ->(lengths) { lengths.flat_map { |length| alphabet.repeated_permutation(length).map(&:join) } }
    suffixes = texts.call(0..4)
    [
      [/ab+\n/, /b{2}a/], [/^a{2}/, /(?<=a)b\n/], [/a(?=b\n)/, /\n\n$/], [/a(?!b)\n?b/, /b(?!\n)a|ba\z/],
      [/(?<=b\n)a{2}/, /b(?=\n)/, /\nb$/],
      { /a\n?/ => /^b|ab\n/, /ba/ => /\n^a/ }, { /a(?!b)/ => /[ab]b/, /\n/ => /a$/ }
    ].each do |patterns|
      lexer = Class.new(Flexr::Lexer) do
        patterns.each { |pattern, trailing| rule(pattern, emit: :TOKEN, **{ followed_by: trailing }.compact) }
      end
      token = /\G(?:#{Regexp.union(patterns.map { |pattern, trailing| /#{pattern}(?=#{trailing})/ })})/
      texts.call(1..4).each do |input|
        errors = [input, StringIO.new(input)].filter_map do |source|
          lexer.new(source).tokens && nil
        rescue Flexr::LexError => e
          e
        end
        next if errors.empty?

        found = errors.map(&:continuation).uniq.then { |all| all.fetch(0) if all.one? && errors.length == 2 }
        message = "#{patterns} on #{input.inspect}: #{found}"
        prefix = input[0, found.byte_pos]
        completions = suffixes.select { |suffix| token.match?(prefix + suffix, errors.first.byte_pos) }
        following = alphabet.select { |char| found.expected_bytes.any? { |range| range.cover?(char.ord) } }
        expect(following).to match_array(completions.filter_map { |suffix| suffix[0] }.uniq), message
        expect(following).not_to include(input[found.byte_pos]), message
        expect(found.suffix&.length).to eq(completions.map(&:length).min), message
        expect(found.eof).to be(found.byte_pos == input.length), message
      end
    end
  end

  it "names the character that an unexpected byte starts" do
    lexer = Class.new(Flexr::Lexer) { rule(/[a-z]+/, emit: :WORD) }
    binary = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      rule(/[a-z]+/n, emit: :WORD)
    end
    message = lambda do |input, klass = lexer|
      klass.new(input).tokens
    rescue Flexr::LexError => e
      e.message
    end

    expect(message.call("ab日")).to eq('unexpected byte "\xE6" of "日" (U+65E5)')
    expect(message.call(StringIO.new("ab\u00a0"))).to eq("unexpected byte \"\\xC2\" of \"\u00a0\" (U+00A0)")
    expect(message.call("ab\xE6\x97")).to eq('unexpected byte "\xE6"')
    expect(message.call("ab1")).to eq('unexpected byte "1"')
    expect(message.call("日".b, binary)).to eq('unexpected byte "\xE6"')
  end

  it "names the state when no token starts with the character" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-zê]+/, emit: :WORD)
      rule(/</) { push_state :TAG }
      state(:TAG) { rule(/[a-z]+/, emit: :NAME) }
    end

    { "ab1" => ["1", :initial], "é" => ["é", :initial], "<1" => ["1", :TAG] }.each do |input, (character, state)|
      expect { lexer.new(input).tokens }.to raise_error(Flexr::LexError) do |error|
        expect(error.diagnostic.help).to eq("no token can start with #{character.inspect} here in state :#{state}")
      end
    end
  end

  it "reports an insertion point for an unfinished token after streamed UTF-8 input" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/😀|\n/, skip: true)
      rule(/"[^"]*"/, emit: :STRING)
    end
    input = "😀\n\"abc"
    scanner = lexer.new(StringIO.new(input), chunk_size: 1, retain_input: false)

    expect { scanner.next_token }.to raise_error(Flexr::LexError) do |error|
      expect(error).to have_attributes(byte_pos: 5, line: 2)
      expect(error.continuation).to have_attributes(byte_pos: 9, suffix: '"', eof: true)
      expect(error.diagnostic).to have_attributes(location: [9, 9], message: "unexpected end of input", help: 'append "\""')
      expect(lexer.new(input + error.continuation.suffix).next_token).to eq([:STRING, '"abc"'])
    end
  end

  it "preserves the matched part of a positive lookahead or trailing context" do
    lookahead = Class.new(Flexr::Lexer) { rule(/foo(?=bar)/, emit: :FOO) }
    trailing = Class.new(Flexr::Lexer) { rule("foo", followed_by: /bar/, emit: :FOO) }

    [lookahead, trailing].each do |lexer|
      expect { lexer.new("foob").next_token }.to raise_error(Flexr::LexError) do |error|
        expect(error.continuation).to have_attributes(byte_pos: 4, expected_bytes: [0x61..0x61], suffix: "ar", eof: true)
        expect(lexer.new("foob#{error.continuation.suffix}").next_token).to eq([:FOO, "foo"])
      end
    end
  end

  it "does not split a UTF-8 scalar in the diagnostic range" do
    lexer = Class.new(Flexr::Lexer) { rule("êz", emit: :WORD) }

    expect { lexer.new("éz").next_token }.to raise_error(Flexr::LexError) do |error|
      expect(error.continuation.byte_pos).to eq(1)
      expect(error.continuation.suffix.bytes).to eq([0xaa, 0x7a])
      expect(error.diagnostic).to have_attributes(location: [0, 2], message: 'unexpected input "é"')
    end
  end

  it "can finish a UTF-8 scalar split by end of input" do
    lexer = Class.new(Flexr::Lexer) { rule("é", emit: :WORD) }
    input = "\xc3".b

    expect { lexer.new(input).next_token }.to raise_error(Flexr::LexError) do |error|
      continuation = error.continuation
      expect(continuation).to have_attributes(byte_pos: 1, expected_bytes: [0xa9..0xa9], eof: true)
      expect(lexer.new(input + continuation.suffix).next_token.first).to eq(:WORD)
    end
  end

  it "keeps the diagnostic at the character start when the buffer holds only its leading byte" do
    lexer = Class.new(Flexr::Lexer) { rule("abcé", emit: :WORD) }
    scanner = lexer.new(StringIO.new("abc😀"), chunk_size: 1, retain_input: false)

    expect { scanner.next_token }.to raise_error(Flexr::LexError) do |error|
      expect(error.continuation).to have_attributes(byte_pos: 3, suffix: "é", eof: false)
      expect(error.diagnostic.location).to eq([3, 3])
    end
    expect(scanner.buffer.bytesize).to eq(4)
  end

  it "uses the parser's expected keyword when reporting candidate bytes" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/[a-z]+/, emit: :WORD)
      keywords({"if" => :IF}, among: :WORD)
    end

    expect { lexer.new("i").next_token(expect: [:IF]) }.to raise_error(Flexr::LexError) do |error|
      expect(error.continuation).to have_attributes(byte_pos: 1, expected_bytes: [0x66..0x66], suffix: "f")
    end
  end

  it "reports an empty completion when the matched prefix only accepts at EOF" do
    lexer = Class.new(Flexr::Lexer) { rule(/a\z/, emit: :WORD) }

    expect { lexer.new("ab").next_token }.to raise_error(Flexr::LexError) do |error|
      expect(error.continuation).to have_attributes(byte_pos: 1, expected_bytes: [], suffix: "", eof: false)
    end
  end

  it "searches for a raised error's continuation only when it is read" do
    lexer = Class.new(Flexr::Lexer) { rule(/ab[cd]/, emit: :WORD) }
    searches = 0
    allow(Flexr::Runtime.const_get(:ErrorContinuation)).to receive(:new).and_wrap_original do |original, *arguments|
      original.call(*arguments).tap do |search|
        allow(search).to receive(:find).and_wrap_original do |find|
          searches += 1
          find.call
        end
      end
    end

    expect { lexer.new("ab!").next_token }.to raise_error(Flexr::LexError) do |error|
      expect(searches).to eq(0)
      expect(error.continuation).to have_attributes(byte_pos: 2, suffix: "c")
      expect(error.diagnostic).to have_attributes(location: [2, 3])
      expect(searches).to eq(1)
    end
  end

  it "searches for the errors of a stream only when they are read, after the stream has discarded their bytes" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/ab[cd]é/, emit: :WORD)
      rule(/x$/, emit: :X)
    end
    scan = lambda do |source, **options|
      errors = []
      scanner = lexer.new(source, **options)
      scanner.on_error = lambda do |error|
        errors << error
        :skip
      end
      expect(scanner.tokens).to eq([[:WORD, "abcé"]])
      errors
    end
    allow(Flexr::Runtime.const_get(:ErrorContinuation)).to receive(:new).and_wrap_original do |original, *arguments|
      original.call(*arguments).tap do |search|
        allow(search).to(receive(:find).and_wrap_original { |find| (@searches += 1) && find.call })
      end
    end
    @searches = 0
    input = "ab!xabcéabc"

    errors = scan.call(StringIO.new(input), chunk_size: 1, retain_input: false)
    expect(@searches).to eq(0)
    described = [errors, scan.call(input)].map { |all| all.map { |error| [error.continuation, error.diagnostic.location, error.diagnostic.message, error.diagnostic.help] } }
    expect(described.first).to eq(described.last)
    expect(errors.map { |error| error.continuation.byte_pos }).to eq([2, 1, 2, 4, 12, 10, 11])
    expect(@searches).to be > 0
  end

  it "keeps the callback's one-byte recovery and gives it the continuation data" do
    lexer = Class.new(Flexr::Lexer) { rule(/ab[cd]/, emit: :WORD) }
    scanner = lexer.new("ab!")
    scanner.on_error = lambda do |error|
      expect(error.continuation).to have_attributes(byte_pos: 2, suffix: "c")
      :token
    end

    expect(scanner.next_token).to eq([:error, "a"])
    expect(scanner.byte_pos).to eq(1)
  end

  it "retains the original failure details when a callback saves an error and changes state" do
    lexer = Class.new(Flexr::Lexer) do
      rule(/ab[cd]/, emit: :WORD)
      state :recovery do
        rule(/./, skip: true)
      end
    end
    scanner = lexer.new("ab!")
    saved = []
    scanner.on_error = lambda do |error|
      saved << error
      scanner.begin_state(:recovery)
      :skip
    end

    expect(scanner.tokens).to eq([])
    expect(saved.fetch(0).diagnostic).to have_attributes(location: [2, 3])
    expect(saved.fetch(0).continuation).to have_attributes(byte_pos: 2, suffix: "c")
  end

  it "finds a continuation without another read after a mismatch" do
    lexer = Class.new(Flexr::Lexer) { rule("abc", emit: :WORD) }
    input = StringIO.new("ab!")
    allow(input).to receive(:read).once.and_call_original

    expect { lexer.new(input, chunk_size: 3).next_token }.to raise_error(Flexr::LexError) do |error|
      expect(error.continuation).to have_attributes(byte_pos: 2, suffix: "c", eof: false)
    end
  end

  it "rebases a completion inside a delegated capture" do
    child = Class.new(Flexr::Lexer) { rule("abc", emit: :WORD) }
    parent = Class.new(Flexr::Lexer) do
      rule(/\[(?<code>[a-z]+)\]/) { delegate child, capture: :code }
    end

    expect { parent.new("[ab]", filename: "outer.txt").next_token }.to raise_error(Flexr::LexError) do |error|
      expect(error).to have_attributes(byte_pos: 1, filename: "outer.txt")
      expect(error.continuation).to have_attributes(byte_pos: 3, suffix: "c", eof: true)
      expect(error.diagnostic.location).to eq([3, 3])
    end
  end

  it "keeps EOF actions and explicit action errors independent of DFA completions" do
    lexer = Class.new(Flexr::Lexer) do
      rule("a") { error!("action error") { raise "unexpected block execution" } }
      on_eof { emit :END }
    end

    expect(lexer.new("").next_token).to eq([:END, ""])
    expect { lexer.new("a").next_token }.to raise_error(Flexr::LexError, "action error") do |error|
      expect(error.continuation).to be_nil
    end
  end
end
