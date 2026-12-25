# frozen_string_literal: true

require "flexr/importer"

RSpec.describe "Rexical import" do
  def import(source, draft: false)
    Dir.mktmpdir("flexr-rexical") do |directory|
      path = File.join(directory, "lexer.rex")
      File.binwrite(path, source)
      result = Flexr::Importer.import(path)
      expect(result.complete?).to be(true), result.warnings.join("\n") unless draft
      result
    end
  end

  def tokens(source, name, input)
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", source))
    scope.const_get(name).new(input).tokens
  end

  # The expected tokens come from the scanner that rexical 1.0.8 generates.
  let(:source) do
    <<~'REX'
      # Sample for rex
      class Sample
      option
        ignorecase

      macro
        BLANK         [\ \t]+   # with an escaped space
        DIGIT         \d+
        DECIMAL       {DIGIT}\.{DIGIT}
        QUOTE         \'

      rule
      # [:state]  pattern  [actions]
                      {QUOTE}         { self.state = :STR;  [:open, text] } # '
        :STR          {QUOTE}         { self.state = nil;   [:close, text] } # '
        :STR          [^{QUOTE}]+     {
                                        [:chars, text]
                                      }
                      {BLANK}         # no action
                      \n
                      {DECIMAL}       { [:float, text.to_f] }
                      {DIGIT}         { [:digit, text.to_i] }
                      print(?!\w)     { @state = :args; [:PRINT, text] }
        :args         ;               { @state = nil; nil }
                      \w+             { [:word, text[0..2]] }
                      .               { [text, text] }
      inner
      end
    REX
  end

  it "imports macros, states, options, and literal token pairs" do
    result = import(source)
    expect(tokens(result.source, "Sample", "Print 1.5 abcd 'it 1' ; x\n=")).to eq([
      [:PRINT, "Print"], [:float, 1.5], [:word, "abc"], [:open, "'"], [:chars, "it 1"], [:close, "'"],
      [";", ";"], [:word, "x"], ["=", "="]
    ])
    expect(result.source).to include("%option caseless", "%x STR", "%s args")
  end

  it "keeps the order of rules with the firstmatch backend" do
    result = import("class Order\nrule\n  \\d+  { [:digit, text] }\n  \\w+  { [:word, text] }\nend\n")
    expect(result.warnings).to include(/"0A" is a counterexample/)
    expect(tokens(result.source, "Order", "1a")).to eq([[:word, "1a"]])
    expect(tokens("%backend firstmatch\n#{result.source}", "Order", "1a")).to eq([[:digit, "1"], [:word, "a"]])
  end

  it "compares a rule without a state against inclusive states" do
    rules = "class States\nrule\n  a  { self.state = :%s; [:A, text] }\n  :%s  ab  { [:AB, text] }\nend\n"
    expect(import(rules.gsub("%s", "inc")).warnings).to include(/"ab" is a counterexample/)
    expect(import(rules.gsub("%s", "EXC")).warnings).not_to include(/counterexample/)
  end

  it "finds a counterexample that needs an unescaped space, punctuation, or a non-ASCII character" do
    result = import("class Blank\nmacro\n  SP  \\ +\nrule\n  \\s+\n  {SP}.(?!b)  { [:SPACED, text] }\n  =\n  =~(?!b)\n  é\n  [^é]?é.\nend\n")
    expect(result.warnings).to include(/rules 0 and 1 differ/, /rules 2 and 3 differ/, /rules 4 and 5 differ/)
  end

  it "imports a repeated character that can match an empty string" do
    result = import(<<~'REX')
      class Remarks
      rule
              "        { self.state = :REM; [:IN, text] }
        :REM  \n       { self.state = nil; [:OUT, text] }
        :REM  .*(?=$)  { [:REMARK, text] }
              [a-z]*   { [:WORD, text] }
              \s*
      end
    REX
    expect(tokens(result.source, :Remarks, "ab \"c d\n\"\ne")).to eq([
      [:WORD, "ab"], [:IN, '"'], [:REMARK, "c d"], [:OUT, "\n"], [:IN, '"'], [:OUT, "\n"], [:WORD, "e"]
    ])
  end

  it "reports code and patterns that it cannot translate" do
    result = import(<<~'REX', draft: true)
      class Partial
      option
        matcheos
      rule
        a     { [:A, convert(text)] }
        b     { self.state = :MISSING; [:B, text] }
        c     { self.state = nil; :C }
        d?    { [:D, text] }
        .*    { self.state = nil; [:REST, text] }
        (?>e|ef)g { [:E, text] }
        \bf   { [:F, text] }
      inner
        def convert(text)
          text
        end
      end
    REX
    expect(result.complete?).to be(false)
    expect(result.warnings).to include(
      /option matcheos/, /translation required: \[:A, convert\(text\)\]/, /state MISSING has no rules/,
      /translation required: self\.state = nil; :C/, %r{/d\?/ can match an empty string}, %r{/\.\*/ can match an empty string}, /atomic group/,
      %r{/\\bf/ cannot see the text before}, /inner code is not imported/
    )
    expect(result.source).to include("# Imported rexical inner code:", "#   def convert(text)", "class Partial < Flexr::Lexer")
  end
end
