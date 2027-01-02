# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"

RSpec.describe "Rouge export" do
  around do |example|
    Dir.mktmpdir("flexr-rouge-") do |directory|
      @directory = directory
      example.run
    end
  end

  def write_file(name, source)
    path = File.join(@directory, name)
    File.binwrite(path, source)
    path
  end

  def export(body, *options, methods: "")
    @source = <<~SPEC
      #{body}
      %%
      raise 'the specification must not execute'
      module Paint
        class Lexer < Flexr::Lexer
          #{methods}
        end
      end
    SPEC
    path = write_file("paint.flexr", @source)
    out = StringIO.new
    err = StringIO.new
    status = Flexr::CLI.run(["export", path, "--to", "rouge", *options], out: out, err: err)
    [status, out.string, err.string]
  end

  def highlights(output, input, scope: Module.new)
    require "rouge"

    Flexr::Source.load_ruby(output, scope)
    klass = scope::Paint::LexerRougeLexer
    expect(klass).to be < Rouge::RegexLexer
    klass.new.lex(input).map { |token, value| [token.qualname, value] }
  end

  it "exports deterministic namespaced states with mapped tokens, channels, and skipped text" do
    body = <<~'SPEC'
      %x quoted
      %%
      [a-z]+  emit :IDENT
      [ ]+  skip
      "#"  [channel: :comment] emit(:IDENT)
      "\""  push :quoted; emit :DELIMITER
      "("  begin_state :quoted; emit :DELIMITER
      <quoted>[a-z]+  emit :CONTENTS
      <quoted>"\""  pop; emit :DELIMITER
    SPEC
    mapping = write_file("tokens.json", JSON.generate(tokens: { IDENT: "Name.Variable", DELIMITER: "Punctuation", CONTENTS: "Literal.String" },
                                                     channels: { comment: "Comment.Single" }))
    status, output, errors = export(body, "--token-map", mapping)
    expect(status).to eq(0), errors
    expect(errors).to be_empty
    expect(output).to include("require \"rouge\"")
    expect(output).to match(/state\s*\(?\s*:root/)
    expect(export(body, "--token-map", mapping)).to eq([0, output, ""])

    expect(highlights(output, 'a # "b" (d" c')).to eq([
      ["Name.Variable", "a"], ["Text", " "], ["Comment.Single", "#"], ["Text", " "],
      ["Punctuation", '"'], ["Literal.String", "b"], ["Punctuation", '"'], ["Text", " "],
      ["Punctuation", "("], ["Literal.String", "d"], ["Punctuation", '"'], ["Text", " "], ["Name.Variable", "c"]
    ])
  end

  it "keeps native firstmatch ordering when Rouge would otherwise select a different token" do
    body = <<~SPEC
      %backend firstmatch
      %%
      a  emit :SHORT
      ab  emit :LONG
      b  emit :TAIL
    SPEC
    mapping = write_file("tokens.json", JSON.generate(tokens: { SHORT: "Keyword", LONG: "Name", TAIL: "Punctuation" }))
    status, output, errors = export(body, "--token-map", mapping)
    expect(status).to eq(0), errors
    expect(highlights(output, "ab")).to eq([%w[Keyword a], %w[Punctuation b]])
  end

  it "looks at the text after a match" do
    status, output, errors = export(<<~'SPEC')
      %%
      (if|end)\b  emit :KEYWORD
      ^x|y$  emit :DELIMITER
      [0-9]+\z  emit :INTEGER
      [0-9]+/"px"  emit :NUMBER
      [a-z]+(?=[ ]*\()  emit :OPERATOR
      [a-z\u00e9]+  emit :NAME
      -\B  emit :STRING
      [-0-9( \n]  skip
    SPEC
    expect(status).to eq(0), errors
    tokens = highlights(output, "if end\u00e9 f (y y\nx x 1px 2 - -a 34").reject { |token| token.first == "Text" }
    expect(tokens).to eq([
      %w[Keyword if], ["Name", "end\u00e9"], %w[Operator f], %w[Name y], %w[Punctuation y], %w[Punctuation x], %w[Name x],
      %w[Literal.Number 1], %w[Name px], %w[Literal.String -], %w[Name a], %w[Literal.Number.Integer 34]
    ])
  end

  it "writes only the matched part of a rule before its lookaheads" do
    status, output, errors = export("%%\nx|y$|z(?=a)  emit :NAME\nv(?=w)  emit :IDENT")
    expect(status).to eq(0), errors
    expect(output.scan(/Regexp\.new\("(.*?)", /).flatten).to eq(["x", "(?:y)(?![^\\\\u{A}])", "(?:z)(?=a)", "(?:v)(?=w)"])
  end

  it "keeps lookaheads inside a regexp and proves the order with them" do
    status, output, errors = export(<<~'SPEC')
      %%
      (?:[^"#]|#(?!\{))+  emit :STRING
      \"                  emit :OPERATOR
      \#\{                emit :KEYWORD
      \#                  emit :COMMENT
    SPEC
    expect(status).to eq(0), errors
    expect(highlights(output, "a\n#b\#{\"#")).to eq([["Literal.String", "a\n#b"], ["Keyword", "\#{"], ["Operator", "\""], ["Literal.String", "#"]])

    status, output, errors = export("%%\n(?:a|ab(?!c))c?  emit :NAME\n[bc]  emit :IDENT")
    expect(status).to eq(0), errors
    expect(output).to include('"(?:ab(?!c)|a)c?"')
  end

  it "maps a String type by its name, and exports the matched text or nil as plain text" do
    mapping = write_file("map.json", JSON.generate("tokens" => { "+" => "Operator" }))
    status, output, errors = export("%%\na  emit \"+\"\nb  emit text\nc  emit nil, text\nd  emit(text, 1)\ne  emit \"-\"", "--token-map", mapping)
    expect(status).to eq(0), errors
    expect(output.scan(/^ +rule .*?Token\["(\w+)"\]/).flatten).to eq(%w[Operator Text Text Text Text])
    expect(export("%%\na  emit text.upcase")).to match([1, "", include("opaque rule action")])
  end

  it "writes the longest choice of a regexp first" do
    status, output, errors = export("%%\na|ab|0|0x[0-9]+|[0-9]+  emit :IDENT")
    expect(status).to eq(0), errors

    expect(highlights(output, "aba0x123")).to eq([%w[Name aba0x123]])
  end

  it "keeps a leading ^ and rejects other anchors" do
    status, output, errors = export(<<~'SPEC')
      %%
      ^\#[^\n]*  emit :COMMENT
      ^if  emit :KEYWORD
      [\#=]  emit :OPERATOR
      [a-z]+  emit :NAME
      [ \n]+  skip
    SPEC
    expect(status).to eq(0), errors
    tokens = highlights(output, "#a\nif #\niffy if\n =").reject { |token| token.first == "Text" }
    expect(tokens).to eq([%w[Comment #a], %w[Keyword if], %w[Operator #], ["Name", "iffy"], ["Name", "if"], ["Operator", "="]])

    ["a\\Z", "(?:^a|b)c", "\\Aa"].each do |pattern|
      status, _output, errors = export("%%\n#{pattern}  emit :IDENT")
      expect(status).not_to eq(0)
      expect(errors).to include("context-dependent")
    end
  end

  it "checks shortest-match states against Rouge's native ordering" do
    body = "%shortest initial\n%%\na  emit :IDENT"
    status, output, errors = export(body)
    expect(status).to eq(0), errors
    expect(highlights(output, "aa")).to eq([%w[Name aa]])

    status, output, errors = export(body.sub("a  emit", "a+  emit"))
    expect(status).not_to eq(0)
    expect(output).to be_empty
    expect(errors).to include('"aa"')
  end

  it "adds the highlighter to an existing class namespace" do
    status, output, errors = export("%%\n!  emit :OPERATOR")
    expect(status).to eq(0), errors
    scope = Module.new
    scope.const_set(:Paint, Class.new)

    expect(highlights(output, "!", scope: scope)).to eq([%w[Operator !]])
  end

  it "reports an overridden emission hook before exporting" do
    methods = <<~SPEC
      def emit(type, value = text)
        super(:COMMENT, value)
      end
    SPEC
    status, output, errors = export("%%\na  emit :IDENT", "--format", "json", methods: methods)

    expect(status).not_to eq(0)
    expect(output).to be_empty
    diagnostic = JSON.parse(errors).first
    expect(diagnostic.fetch("message")).to include("emit")
    first, last = diagnostic.fetch("location")
    expect(@source.byteslice(first...last)).to include("emit")
  end

  it "keeps keywords apart from longer names, also with /i" do
    status, output, errors = export(<<~'SPEC')
      %%
      (?i:as|key)  emit :KEYWORD, text.upcase
      [0-9]+  emit :INTEGER, text.to_i
      [A-Za-z_][A-Za-z_0-9]*  emit :NAME, "#{text}!"
      =  emit :OPERATOR
      ==  emit :PUNCTUATION
      [ ]+  skip
    SPEC
    expect(status).to eq(0), errors

    # /i also matches the long s, which the name rule does not read.
    tokens = highlights(output, "AS as1 key keys = == 12 aſ1").reject { |token| token.first == "Text" }
    expect(tokens).to eq([
      ["Keyword", "AS"], ["Name", "as1"], ["Keyword", "key"], ["Name", "keys"], ["Operator", "="], ["Punctuation", "=="],
      ["Literal.Number.Integer", "12"], ["Keyword", "aſ"], ["Literal.Number.Integer", "1"]
    ])
  end

  it "proves the order of many keywords and Unicode names within the default limit" do
    words = ("aa".."bz").map { |word| "k#{word}" }
    status, output, errors = export("%%\n#{words.map { |word| "#{word}  emit :KEYWORD\n" }.join}[\\p{L}_][\\p{L}\\p{N}_]*  emit :NAME\n[ ]+  skip")
    expect(status).to eq(0), errors
    expect(highlights(output, "kab kabé é１ kbz").reject { |token| token.first == "Text" })
      .to eq([%w[Keyword kab], %w[Name kabé], %w[Name é１], %w[Keyword kbz]])
  end

  it "guards the keywords of every state and without regard to case after one proof" do
    words = ("a".."l").map { |word| "k#{word}" }
    caseless = "%option caseless\n%%\n#{words.map { |word| "#{word}  emit :KEYWORD\n" }.join}[a-z]+  emit :NAME"
    states = words.map.with_index { |word, index| "<S#{index}>#{word}  begin_state :S#{(index + 1) % words.length}\n" }
    inclusive = "%s #{words.each_index.map { |index| "S#{index}" }.join(' ')}\n%%\n#{states.join}go  push :S0\n[a-z]+  emit :NAME"
    [caseless, inclusive].each do |body|
      proofs = 0
      allow(Flexr::Source::SemanticDiff).to(receive(:new).and_wrap_original { |original, *args, **options| (proofs += 1) && original.call(*args, **options) })
      status, _output, errors = export(body)
      expect(status).to eq(0), errors
      expect(proofs).to be <= 3
    end
  end

  it "looks a few characters ahead where an earlier rule wins ties" do
    status, output, errors = export(<<~'SPEC')
      %keywords NAME "if" "in"
      %%
      [0-9]+  emit :INTEGER
      [0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?  emit :FLOAT
      [a-z]+(-[a-zé]+)*  emit :NAME
      [-.+]  emit :OPERATOR
      [ ]+  skip
    SPEC
    expect(status).to eq(0), errors

    tokens = highlights(output, "12 12.5 1. 3e+10 4e 5e- if-é in- 10.25").reject { |token| token.first == "Text" }
    integer, float = %w[Integer Float].map { |name| "Literal.Number.#{name}" }
    expect(tokens).to eq([
      [integer, "12"], [float, "12.5"], [integer, "1"], %w[Operator .], [float, "3e+10"], [integer, "4"], %w[Name e], [integer, "5"],
      %w[Name e], %w[Operator -], %w[Name if-é], %w[Keyword in], %w[Operator -], [float, "10.25"]
    ])
  end

  it "finds a lookahead for each choice of an integer rule" do
    status, output, errors = export("%%\n0|[1-9][0-9]*  emit :INTEGER\n(0|[1-9][0-9]*)(\\.[0-9]+)?  emit :FLOAT\n[ ]  skip")
    expect(status).to eq(0), errors

    # Rouge joins neighbors with the same token.
    tokens = highlights(output, "00 10 0.5 120.75").reject { |token| token.first == "Text" }
    expect(tokens.map { |name, text| [name[/\w+\z/], text] })
      .to eq([%w[Integer 00], %w[Integer 10], %w[Float 0.5], %w[Float 120.75]])
  end

  it "highlights block comments and triple-quoted strings, and falls back where they are not closed" do
    rules = "%%\n\\/\\*(?~\\*\\/)\\*\\/|\\/\\/.*  emit :COMMENT\n\\\"\\\"\\\"(?~\\\"\\\"\\\")\\\"\\\"\\\"  emit :STRING\n[\\/\\\"]  emit :OPERATOR\n[a-z\\n* ]+  emit :NAME"
    status, output, errors = export(rules)
    expect(status).to eq(0), errors

    expect(highlights(output, "a/* b\n*/ /b//c\n\"\"\"a\"b\"\"\"\"\"\"\"/* c").map { |name, text| [name[/\w+\z/], text] })
      .to eq([%w[Name a], ["Comment", "/* b\n*/"], ["Name", " "], %w[Operator /], %w[Name b], %w[Comment //c], ["Name", "\n"],
              ["String", '"""a"b"""""'], ["Operator", '""/'], ["Name", "* c"]])
  end

  it "highlights text that a lazy quantifier ends" do
    status, output, errors = export("%%\n\\/\\*(.|\\n)*?\\*\\/  emit :COMMENT\n\\\".*?\\\"  emit :STRING\n[a-z]+  emit :NAME\n[\\/\\\" \\n]  emit :OPERATOR")
    expect(status).to eq(0), errors

    expect(highlights(output, "a/*b\n**/\"c\"d\"\ne/").map { |name, text| [name[/\w+\z/], text] })
      .to eq([%w[Name a], ["Comment", "/*b\n**/"], ["String", '"c"'], %w[Name d], ["Operator", "\"\n"], %w[Name e], %w[Operator /]])
  end

  it "looks ahead only to the first longer match" do
    integer = "[1-9](_?[0-9])*"
    status, output, errors = export("%%\n#{integer}  emit :INTEGER\n#{integer}(\\.[0-9]+)?([eE][+-]?[0-9]+)?  emit :FLOAT\n[ ]  skip")
    expect(status).to eq(0), errors

    tokens = highlights(output, "1_000 1_0.5 1_0e+7").reject { |token| token.first == "Text" }
    expect(tokens.map { |name, text| [name[/\w+\z/], text] }).to eq([%w[Integer 1_000], %w[Float 1_0.5], %w[Float 1_0e+7]])
  end

  it "highlights the words of a keyword table" do
    status, output, errors = export(<<~SPEC)
      %keywords NAME "if" "in" "int" "été" "inf" => :INTEGER "x-y"
      %%
      [0-9]+  emit :INTEGER
      [a-zé][a-zé-]*  emit :NAME
      "in"  [channel: :comment, priority: -1] emit :NAME
      [ ]+  skip
    SPEC
    expect(status).to eq(0), errors

    tokens = highlights(output, "if iffy in int into été inf 1 x-y x-yz").reject { |token| token.first == "Text" }
    expect(tokens).to eq([
      %w[Keyword if], %w[Name iffy], %w[Keyword in], %w[Keyword int], %w[Name into], %w[Keyword été],
      %w[Literal.Number.Integer inf], %w[Literal.Number.Integer 1], %w[Keyword x-y], %w[Name x-yz]
    ])
  end

  it "maps the token types of keywords" do
    mapping = write_file("tokens.json", JSON.generate(tokens: { TRUE: "Keyword.Constant" }))
    rules = "%keywords NAME \"if\" \"true\"\n%%\n[a-z]+  emit :NAME\n[ ]  skip"
    status, output, errors = export(rules, "--token-map", mapping)
    expect(status).to eq(0), errors
    expect(highlights(output, "if true").map(&:first)).to eq(%w[Keyword Text Keyword.Constant])
  end

  it "rejects keywords that depend on a line start or on the order of alternatives" do
    ["%keywords NAME \"if\"\n%%\n^[a-z]+  emit :NAME", "%backend firstmatch\n%keywords NAME \"if\"\n%%\n[a-z]+  emit :NAME"].each do |rules|
      expect(export(rules)).to match([1, "", include("Rouge export cannot represent keyword_tables")])
    end
  end

  it "writes Unicode properties and POSIX classes as code points" do
    status, output, errors = export(<<~'SPEC')
      %%
      [[:space:]]+  skip
      [[:digit:]]  emit :INTEGER
      (?i:\p{Greek}){2}  emit :NAME
      [^\p{Greek}[:space:][:digit:]]  emit :OPERATOR
    SPEC
    expect(status).to eq(0), errors
    expect(output).not_to match(/\\p|\[:/)

    tokens = highlights(output, "٣\u3000αΩ+").reject { |token| token.first == "Text" }
    expect(tokens).to eq([%w[Literal.Number.Integer ٣], %w[Name αΩ], %w[Operator +]])
  end

  it "tries longer rules first" do
    status, output, errors = export(<<~'SPEC')
      %%
      [=<>!+]  emit :OPERATOR
      [0-9]+  emit :INTEGER
      ==|<=|>=|!=  emit :PUNCTUATION
      [0-9]+\.[0-9]+  emit :FLOAT
      [a-z]+  emit :NAME
      if  emit :KEYWORD
      [ .]  skip
    SPEC
    expect(status).to eq(0), errors

    # `if` still loses the tie against the earlier name rule.
    tokens = highlights(output, "+== 1 1.5 if 2.").reject { |token| token.first == "Text" }
    expect(tokens).to eq([
      ["Operator", "+"], ["Punctuation", "=="], ["Literal.Number.Integer", "1"], ["Literal.Number.Float", "1.5"],
      ["Name", "if"], ["Literal.Number.Integer", "2"]
    ])
  end

  it "rejects a value that can change the lexer" do
    status, _output, errors = export("%%\na  emit :A, text.to_i(push(:other))\nb  emit :B, other_method")

    expect(status).not_to eq(0)
    expect(errors.scan("opaque rule action").length).to eq(2)
  end

  it "names the search limit when it stops the proof after a repair" do
    body = "%%\nif  emit :KEYWORD\n[a-z]+  emit :NAME\n[0-9]+  emit :INTEGER"
    failures = (10..100).step(10).filter_map do |limit|
      status, _output, errors = export(body, "--max-dfa-states", limit.to_s)
      errors unless status.zero?
    end

    expect(failures.length).to be_between(1, 9)
    expect(failures).to all(include("could not be verified in state :initial").and(include("note: search limit reached; raise --max-dfa-states")))
  end

  it "reports the shortest rule-selection witness and preserves an existing output on failure" do
    body = <<~SPEC
      %%
      a  emit :SHORT
      a(bcbcb)?  emit :LONG
      [bc]  emit :TAIL
    SPEC
    path = write_file("highlight.rb", "existing\n")
    status, output, errors = export(body, "-o", path)

    expect(status).not_to eq(0)
    expect(output).to be_empty
    expect(errors).to match(/witness|differ|counterexample/i)
    expect(errors).to include('"abcbcb"')
    expect(errors).to match(/paint\.flexr:3:\d+/)
    expect(File.binread(path)).to eq("existing\n")
  end

  {
    "%%\n\\ba  emit :WORD" => [/context/i, "\\ba"],
    "%%\n(?<=x)a  emit :AFTER_X" => [/lookbehind|lookaround|context/i, "(?<=x)"],
    "%%\na  emit(dynamic_token)" => [/action|opaque/i, "emit(dynamic_token)"]
  }.each do |body, (reason, unsupported)|
    it "locates unsupported source in #{body}" do
      status, output, errors = export(body, "--format", "json")

      expect(status).not_to eq(0)
      expect(output).to be_empty
      diagnostic = JSON.parse(errors).first
      expect(diagnostic.fetch("message")).to match(reason)
      first, last = diagnostic.fetch("location")
      offset = @source.b.index(unsupported)
      expect(first).to be < offset + unsupported.bytesize
      expect(last).to be > offset
    end
  end

  it "reports every rule it cannot represent" do
    status, output, errors = export("%%\n(?<=x)a  emit :AFTER_X\nb  emit(dynamic_token)", "--format", "json")

    expect(status).not_to eq(0)
    expect(output).to be_empty
    expect(JSON.parse(errors).map { |diagnostic| diagnostic.fetch("code") }).to eq(%w[FLEXR-E036 FLEXR-E036])
  end

  it "rejects a mapping whose token entries are not an object" do
    mapping = write_file("tokens.json", '{"tokens":["Name.Variable"]}')
    status, output, errors = export("%%\n!  emit :OPERATOR", "--token-map", mapping)

    expect(status).not_to eq(0)
    expect(output).to be_empty
    expect(errors.lines.first).to match(/tokens.*(object|mapping|hash)/i)
  end

  it "writes a verified artifact to the requested output" do
    path = File.join(@directory, "highlight.rb")
    body = "%%\n!  emit :OPERATOR"
    status, output, errors = export(body, "-o", path)

    expect(status).to eq(0), errors
    expect(output).to be_empty
    expect(File.binread(path)).to include("LexerRougeLexer")
  end
end
