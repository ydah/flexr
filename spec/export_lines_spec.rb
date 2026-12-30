# frozen_string_literal: true

require "flexr/export/lines"

RSpec.describe Flexr::Export::Lines do
  def machine(pattern)
    lexer = Class.new(Flexr::Lexer) { rule(pattern, emit: :T) }
    lexer.compile!.machines.fetch(:initial).dfa
  end

  def region(source)
    region = described_class.regexp_region(Flexr::Regexp::Parser.new(source).parse)
    region&.to_h&.compact
  end

  it "finds the shortest text that continues after a line feed" do
    {
      /ab/ => nil, /a\n/ => nil, /a\nb/ => "a\nb", /(?:abc|z)\n(?:de|f)/ => "z\nf", /a[^b]*b/ => "a\nb", /\n+/ => "\n\n",
      /a\n(?:\u{1F600}|bc)/ => "a\nbc", /é\né/ => "é\né"
    }.each do |regexp, text|
      witness = described_class.crossing_witness(machine(regexp))
      expect([regexp, witness, witness&.encoding]).to eq([regexp, text, text&.encoding])
    end
  end

  it "finds text that ends with a line feed" do
    { /ab/ => [nil, false], /\n/ => [nil, true], /a\n/ => ["a\n", true], /a\nb/ => [nil, false], /é?\n/ => ["é\n", true],
      /\n+/ => ["\n\n", true] }.each do |regexp, (text, single)|
      dfa = machine(regexp)
      expect([regexp, described_class.terminal_line_feed_witness(dfa), described_class.line_feed?(dfa)]).to eq([regexp, text, single])
    end
  end

  it "extends a prefix to the shortest input that starts with a match" do
    { ["ab", /a/] => "ab", ["ab", /abcd|abz/] => "abz", ["ab", /b/] => nil, ["ab", /ac/] => nil, ["é", /éa/] => "éa",
      ["ab", /ab/] => "ab" }.each do |(prefix, regexp), text|
      expect([prefix, regexp, described_class.shared_start(machine(regexp), prefix)]).to eq([prefix, regexp, text])
    end
  end

  it "finds a match that starts with one of the characters" do
    { [/abc|zz/, /[a-y]/] => "abc", [/abc|zz/, /[a-z]/] => "abc", [/abc/, /[b-z]/] => nil, [/éa|日/, /[é日]/] => "éa", [/éa/, /[^é]/] => nil,
      [/éa/, /é/] => "éa", [/日本|日/, /[^a]/] => "日", [/\u{1F600}x/, /[\u{1F600}-\u{1F610}]/] => "\u{1F600}x" }.each do |(regexp, first), text|
      expect([regexp, first, described_class.start_within(machine(regexp), machine(first))]).to eq([regexp, first, text])
    end
  end

  it "recognizes repeated sets that contain a line feed" do
    { "[\\n ]+" => [[10, 10], [32, 32]], "[ ]+" => nil, "[\\n ]*" => nil, "[\\n ]{1,3}" => nil, "[\\n ]{2,}" => nil, "[\\n ]" => nil,
      "(?:\\nab)+" => nil }.each do |source, ranges|
      expect([source, described_class.run(Flexr::Regexp::Parser.new(source).parse)]).to eq([source, ranges])
    end
  end

  it "recognizes absence regions, and what follows a closing text that overlaps itself" do
    {
      "/\\*(?~\\*/)\\*/" => ["/*", "*/"], "<(?~>)>" => %w[< >], "a(?~ab)ab" => %w[a ab], "a(?~aa)aa" => %w[a aa a], "a(?~aba)aba" => %w[a aba ba],
      "\"(?~\"\"\")\"\"\"" => ['"', '"""', '""', '"'], "a(?~abcab)abcab" => %w[a abcab cab],
      "a(?~b)c" => nil, "(?~b)b" => nil, "a(?~b)" => nil, "\\n(?~b)b" => nil, "a(?~\\n)\\n" => nil,
      "[ab](?~c)c" => nil, "a(?~b)[bc]" => nil, "a(?~[bc])b" => nil, "ab" => nil, "a" => nil
    }.each do |source, (open, close, *tails)|
      expect([source, region(source)]).to eq([source, open && { kind: :upto, open: open, close: close }])
      expect(described_class.regexp_region(Flexr::Regexp::Parser.new(source).parse).tails).to eq(tails) if open
    end
  end

  it "recognizes delimited regions only when the first delimiter outside an escape ends them" do
    delimited = ->(delimiter, body, escape = nil, escaped = nil) { { kind: :delimited, open: delimiter, close: delimiter, escape: escape, escaped: escaped, body: body }.compact }
    outside = lambda do |*characters|
      described_class.set(Flexr::Regexp::Parser.new("[^#{characters.map { |c| "\\x{#{c.ord.to_s(16)}}" }.join}]").parse)
    end
    {
      '"[^"]*"' => delimited.call('"', outside.call('"')),
      '"(?:\\\\[^a]|[^"\\\\])*"' => delimited.call('"', outside.call('"', "\\"), "\\", outside.call("a")),
      "'(?:''|[^'])*'" => delimited.call("'", outside.call("'"), "'", [[39, 39]]),
      "'(?:'a|[^'])*'" => nil,
      '"[^"]+"' => nil, '"[^"]{0,3}"' => nil, "\"[^\"]*'" => nil, '"[^a]*"' => nil, '"(?:\\\\[^a]|[^"])*"' => nil,
      '"(?:\\\\[^a]|!!|[^"\\\\!])*"' => nil, '"(?:[a-c]|[^"a-c])*"' => nil, '"(?:\\\\ab|[^"\\\\])*"' => nil, '"(?:[!?]a|[^"!?])*"' => nil,
      '\\n[^\\n]*\\n' => nil, '"[^"]*"a' => nil, '"[^"]*' => nil, "[ab][^ab]*[ab]" => nil
    }.each do |source, expected|
      expect([source, region(source)]).to eq([source, expected])
    end
  end
end
