# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"
require "flexr/export/ecmascript_check"

RSpec.describe "editor grammar export" do
  around do |example|
    Dir.mktmpdir("flexr-export-") do |directory|
      @directory = directory
      example.run
    end
  end

  def write_file(name, source)
    path = File.join(@directory, name)
    File.binwrite(path, source)
    path
  end

  def export(target, body, *options)
    body = "%%\n#{body}" unless body.start_with?("%")
    @source = "#{body}\n%%\nraise 'the specification must not execute'\nmodule Paint\n  class Lexer < Flexr::Lexer\n  end\nend\n"
    path = write_file("paint.flexr", @source)
    out = StringIO.new
    err = StringIO.new
    status = Flexr::CLI.run(["export", path, "--to", target, *options], out: out, err: err)
    [status, out.string, err.string]
  end

  it "checks an exported file without writing it" do
    grammar = File.join(@directory, "paint.json")
    check = ->(body) { export("textmate", body, "-o", grammar, "--check") }

    expect(check.call("a  emit :A")).to eq([1, "", "error: #{grammar} does not exist; run the same command without --check\n"])
    expect(File).not_to exist(grammar)
    expect(export("textmate", "a  emit :A", "-o", grammar)).to eq([0, "", ""])
    expect(check.call("a  emit :A")).to eq([0, "", ""])

    before = File.binread(grammar)
    expect(check.call("b  emit :A")).to eq([1, "", "error: #{grammar} is out of date; run the same command without --check\n"])
    expect(File.binread(grammar)).to eq(before)
    expect(export("textmate", "a  emit :A", "--check")).to match([2, anything, /\Aerror: --check requires --output for export\n/])
  end

  def exported(target, body, *options)
    status, output, errors = export(target, body, *options)
    expect(status).to eq(0), errors
    expect(errors).to be_empty
    JSON.parse(output)
  end

  def diagnostic(target, body, *options)
    status, output, errors = export(target, body, "--format", "json", *options)
    expect(status).not_to eq(0)
    expect(output).to be_empty
    JSON.parse(errors).first
  end

  def located_source(diagnostic)
    first, last = diagnostic.fetch("location")
    @source.byteslice(first...last)
  end

  def node? = system("node", "--version", out: File::NULL, err: File::NULL)

  # Ruby cannot read Oniguruma's \x{...} escapes; they denote the same code points as Onigmo's \u{...}.
  def onigmo(source) = Regexp.new(source.gsub("\\x{", "\\u{"))

  describe "the export framework" do
    it "lists the available targets and rejects an unknown one" do
      expect(Flexr::Export.names).to eq(%w[rouge textmate monarch])
      expect { Flexr::Export.target("vim") }.to raise_error(ArgumentError, /rouge, textmate, or monarch/)

      status, output, errors = export("vim", '"!"  emit :OPERATOR')
      expect(status).not_to eq(0)
      expect(output).to be_empty
      expect(errors).to include("unsupported export format").and include("rouge, textmate, or monarch")
    end

    it "keeps the Rouge exporter available under its previous name" do
      expect(Flexr::Source::RougeExporter).to be(Flexr::Export.target("rouge"))
    end

    it "describes each target's semantic model and lists every blocker" do
      source = <<~RUBY
        %%
        (?<=x)a  emit :AFTER_X
        b  emit(dynamic_token)
        %%
        class BlockedLexer < Flexr::Lexer
        end
      RUBY
      parsed = Flexr::Source.read("blocked.flexr", source)
      compiled = Flexr::CLI.compile(parsed)
      %w[rouge textmate monarch].each do |name|
        target = Flexr::Export.target(name).new(parsed, compiled: compiled, backend: :table)
        expect(target.name).to eq(name)
        expect(target.semantics.description).to be_a(String).and match(/first|order/i)
        expect(target.blockers.map(&:code)).to eq(%w[FLEXR-E036 FLEXR-E036])
        expect(target.blockers.map(&:message)).to contain_exactly(match(/lookbehind|context/i), match(/action|opaque/i))
      end

      status, output, errors = export("textmate", source.lines[1..2].join, "--format", "json")
      expect(status).not_to eq(0)
      expect(output).to be_empty
      expect(JSON.parse(errors).length).to eq(2)
    end

    it "names a lookbehind with variable length as the reason and suggests a block that it accepts" do
      %w[rouge textmate monarch].each do |target|
        expect(diagnostic(target, "(?<=[=(]\\s*)x  emit :IDENT").fetch("message")).to include("lookbehind with variable length")
      end
      note = diagnostic("textmate", "a[^b]+b  emit :IDENT").fetch("note")
      block, string = note.scan(/(\\\S+)/).flatten
      expect([block, string]).to eq(["\\/\\*(?~\\*\\/)\\*\\/", '\\"(?:\\\\.|[^"\\\\])*\\"'])
      expect(exported("textmate", "#{block}  emit :COMMENT\n#{string}  emit :STRING").to_s.scan('"begin"').length).to eq(2)
    end

    it "validates token maps against the target's naming rules" do
      mapping = write_file("tokens.json", JSON.generate(tokens: { OPERATOR: "Not A Scope" }))
      %w[textmate monarch].each do |target|
        status, output, errors = export(target, '"!"  emit :OPERATOR', "--token-map", mapping)
        expect(status).not_to eq(0)
        expect(output).to be_empty
        expect(errors.lines.first).to match(/token map tokens.*names/i)
      end
    end
  end

  describe "TextMate" do
    let(:numbers) do
      <<~SPEC
        [0-9]+  emit :NUMBER
        [0-9]+\\.[0-9]+  emit :FLOAT
        [ ]+  skip
      SPEC
    end

    it "orders patterns by priority, maps scopes, and leaves skipped text unscoped" do
      body = numbers.sub("emit :FLOAT", "[priority: 1] emit :FLOAT")
      mapping = write_file("tokens.json", JSON.generate(tokens: { FLOAT: "constant.numeric.float.paint" }))
      grammar = exported("textmate", body, "--token-map", mapping)

      expect(grammar.fetch("scopeName")).to eq("source.paint.lexer")
      expect(grammar.fetch("patterns")).to eq([{ "include" => "#initial" }])
      patterns = grammar.dig("repository", "initial", "patterns")
      expect(patterns.map { |pattern| pattern["name"] }).to eq(["constant.numeric.float.paint", "constant.numeric", nil])
      expect(onigmo(patterns.fetch(0).fetch("match")).match("12.5").to_s).to eq("12.5")
      expect(export("textmate", body, "--token-map", mapping)).to eq([0, JSON.pretty_generate(grammar) << "\n", ""])
    end

    it "reports the shortest input where ordered patterns select a different rule" do
      found = diagnostic("textmate", numbers.sub("\\.[0-9]+", "(\\.[0-9]{4,})?"))

      expect(found.fetch("code")).to eq("FLEXR-E036")
      expect(found.fetch("message")).to include("TextMate").and include('"0.0000"')
    end

    it "reports the rules that no order or lookahead can express, not the ones it repaired" do
      rules = "\"=\"  emit :ASSIGN\n\"==\"  emit :EQUAL\n[0-9]+  emit :INTEGER\n[0-9]+(-[0-9]{2}-[0-9]{2})?  emit :DATE"
      expect(diagnostic("textmate", rules).fetch("message")).to include('"0-00-00"')
    end

    it "writes the choices of a rule as patterns when one lookahead is wrong for some of them" do
      patterns = exported("textmate", "-?(0|[1-9][0-9]*)  emit :INTEGER\n-?(0|[1-9][0-9]*)(\\.[0-9]+)?  emit :FLOAT")
      expect(patterns.dig("repository", "initial", "patterns").map { |pattern| pattern.fetch("match") })
        .to eq(["(?:-?0)(?!\\.[0-9])", "(?:-?[1-9][0-9]*)(?![0-9]|\\.[0-9])", "-?(?:0|[1-9][0-9]*)(?:\\.[0-9]+)?"])
    end

    it "writes the choices of a rule as patterns when they cross line feeds in different ways" do
      patterns = exported("textmate", "'[^']*'|\\\"[^\"]*\\\"  emit :STRING\n[^{'\"]+|\"{\"  emit :NAME").dig("repository", "initial", "patterns")
      expect(patterns.map { |pattern| pattern.values_at("begin", "end", "name") })
        .to eq([["'", "'", "string.quoted"], ["\"", "\"", "string.quoted"], [nil, nil, "variable.other"], [nil, nil, "variable.other"]])
      expect(patterns.last.fetch("match")).to eq("\\{")
    end

    it "keeps a rule whole when one of its choices cannot be exported" do
      found = diagnostic("textmate", "a\\nb|c  emit :NAME")
      expect(found.fetch("message")).to include("one line at a time").and include('"a\nb"')
    end

    it "writes POSIX classes as code points" do
      match = exported("textmate", "[[:blank:]]+  skip").dig("repository", "initial", "patterns", 0, "match")

      expect(match).not_to include("[:")
      expect(onigmo(match).match(" \t\u3000x").to_s).to eq(" \t\u3000")
    end

    it "keeps a leading ^ as the first character of the pattern" do
      patterns = exported("textmate", "^if  emit :KEYWORD\n^\\/\\*(?~\\*\\/)\\*\\/  emit :COMMENT\n[a-z]+  emit :NAME").dig("repository", "initial", "patterns")

      expect(patterns.first.fetch("match")).to eq("^(?:(?:if)(?![a-z]))")
      expect(patterns.fetch(1).fetch("begin")).to start_with("^")
    end

    it "tries a longer rule before a shorter one" do
      patterns = exported("textmate", numbers).dig("repository", "initial", "patterns")

      expect(patterns.map { |pattern| pattern["name"] }).to eq(["constant.numeric.float", "constant.numeric", nil])
    end

    it "renders case-insensitive rules without regexp flags" do
      grammar = exported("textmate", "(?i:0x[0-9a-f]+)  emit :NUMBER")
      match = grammar.dig("repository", "initial", "patterns", 0, "match")

      expect(match).not_to include("(?i")
      expect(onigmo(match).match("0XaB9").to_s).to eq("0XaB9")
    end

    it "ends a string with doubled delimiters at a single delimiter" do
      grammar = exported("textmate", "'(?:''|[^'])*'  emit :STRING")

      expect(grammar.dig("repository", "initial", "patterns")).to eq([
        { "begin" => "'", "end" => "'(?!')", "name" => "string.quoted", "patterns" => [{ "match" => "''" }] }
      ])
    end

    it "splits a block comment and an escaped string into begin and end patterns" do
      body = <<~'SPEC'
        "/*"(?~"*/")"*/"  emit :COMMENT
        \"(?:\\.|[^"\\])*\"  emit :STRING
        [ \t]+  skip
        \n  skip
      SPEC
      patterns = exported("textmate", body).dig("repository", "initial", "patterns")

      comment, string = patterns.first(2)
      expect(comment).to include("begin" => "/\\*", "end" => "\\*/", "name" => "comment")
      expect(string).to include("begin" => '"', "end" => '"', "name" => "string.quoted")
      expect(string.fetch("patterns").length).to eq(1)
      escape = onigmo(string.dig("patterns", 0, "match"))
      expect(escape.match('\\"').to_s).to eq('\\"')
      expect(escape.match("\\\n")).to be_nil
    end

    it "rejects a rule that can continue after a line feed" do
      found = diagnostic("textmate", "x\\n+y  emit :IDENT")

      expect(found.fetch("message")).to match(/one line at a time/).and include('"x\ny"')
      expect(located_source(found)).to include("x\\n+y")
    end

    it "checks ECMAScript regexps on inputs with the text after a match" do
      inputs = nil
      allow(Flexr::Export::EcmascriptCheck).to receive(:new).and_return(instance_double(Flexr::Export::EcmascriptCheck).tap do |check|
        allow(check).to receive(:first_difference) { |_pairs, samples| (inputs = samples) && nil }
      end)
      exported("monarch", "ab(?=cd)  emit :IDENT")

      expect(inputs).to include("abcd")
    end

    it "rejects a rule that depends on the text after a line feed" do
      ["x(?=\\s*y)", "\\n(?=y)", "\\s+(?=y)", "\\/\\*(?~\\*\\/)\\*\\/(?!y)", "x/\\ny", "(?:x(?=\\s*y)|z)+", "(?!y)\\n", "(?:x(?=y(?!\\n*z))|z)+"].product(%w[textmate monarch]).push(["x(?=\\n)", "textmate"], ["x\\z", "textmate"]).each do |rule, target|
        found = diagnostic(target, "#{rule}  emit :IDENT")
        expect([rule, target, found.fetch("message")]).to match([rule, target, /one line at a time, but this rule depends on the text after a line feed/])
        expect(located_source(found)).to include(rule)
        expect(found["note"].to_s).to rule.match?(/\(\?=\\n|\\z/) ? include("write $ for the end of a line") : eq("")
      end
      expect(exported("monarch", "(?:x$|y)+(?=[ ]*$)  emit :IDENT").dig("tokenizer", "root", 0, 0)).to eq("(?:(?:x(?![^\\x0A])|y)+)(?= *(?![^\\x0A]))")
      expect(exported("monarch", "x(?=\\n)  emit :IDENT").dig("tokenizer", "root", 0, 0)).to eq("(?:x)(?=\\x0A)")
    end

    it "rejects visible text whose match depends on an artificial final line feed" do
      body = "x+\\n  [priority: 1] emit :KEYWORD\nx+  emit :IDENT"
      found = diagnostic("textmate", body)

      expect(found).to include("code" => "FLEXR-E036", "message" => match(/line feed at the end of the document/))
      expect(found.fetch("message")).to include('"x\n"')
      expect(located_source(found)).to eq(body.lines.first.chomp)
    end

    it "continues a character run on the next line when no earlier rule can start inside it" do
      patterns = exported("textmate", "\\s+  skip\n[a-z]+  emit :IDENT").dig("repository", "initial", "patterns")

      expect(patterns.first).to eq("match" => "[\\x{9}-\\x{D} ]+")
    end

    it "rejects an earlier rule that could start inside a character run on the next line" do
      found = diagnostic("textmate", "\\t+x  emit :TABBED\n[ \\t\\n]+  skip\n[a-z]+  emit :IDENT")

      expect(found.fetch("message")).to match(/next line/).and include('"\n\tx"')
      expect(located_source(found)).to eq("\\t+x  emit :TABBED")
    end

    it "rejects a later rule that could match where a multiline rule starts" do
      body = <<~SPEC
        \\"[^"]*\\"  emit :STRING
        \\"  emit :QUOTE
      SPEC
      found = diagnostic("textmate", body)

      expect(found.fetch("message")).to match(/multiline rule/).and include('"\""')
      expect(located_source(found)).to eq(%(\\"  emit :QUOTE))
      expect(found.fetch("note")).to include("--allow-unclosed")
    end

    it "accepts such a rule with --allow-unclosed, but still proves the choices for closed text" do
      body = "\\/\\*(?~\\*\\/)\\*\\/  emit :COMMENT\n\\/  emit :OPERATOR"
      expect(exported("textmate", body, "--allow-unclosed").dig("repository", "initial", "patterns"))
        .to eq([{ "begin" => "/\\*", "end" => "\\*/", "name" => "comment" }, { "match" => "/", "name" => "keyword.operator" }])

      status, _, errors = export("textmate", "#{body}\n\\/\\*a\\*\\/b?  emit :NAME", "--allow-unclosed")
      expect([status, errors]).to match([1, include("rule selection differs")])
    end

    it "ends a block at the last closing text that overlaps the first one" do
      patterns = exported("textmate", "\\\"\\\"\\\"(?~\\\"\\\"\\\")\\\"\\\"\\\"  emit :STRING").dig("repository", "initial", "patterns")
      expect(patterns).to eq([{ "begin" => '"""', "end" => '"""(?:""|")?', "name" => "string.quoted" }])
    end

    it "recognizes blocks and strings by their language, however the rule is written" do
      comment = { "begin" => "/\\*", "end" => "\\*/" }
      any = "[\\x{0}-\\x{D7FF}\\x{E000}-\\x{10FFFF}]"
      escaped = ->(quotes, set) { { "begin" => quotes, "end" => quotes, "patterns" => [{ "match" => "\\\\#{set}" }] } }
      {
        '\/\*([^*]|\*+[^*\/])*\*+\/' => comment, '\/\*(.|\n)*?\*\/' => comment, '\/\*((?!\*\/)(.|\n))*\*\/' => comment,
        '<!--([^-]|-+[^->]|->|-?>)*--+>' => { "begin" => "<!--", "end" => "-->" }, '«(?m:.*?)»' => { "begin" => "\\x{AB}", "end" => "\\x{BB}" },
        '\"([^"\\\\]+|\\\\(.|\n))*\"' => escaped.call('"', any), '\"[^"\\\\]*(\\\\.[^"\\\\]*)*\"' => escaped.call('"', "[^\\x{A}]"),
        '\"\"\"([^"\\\\]|\\\\(.|\n)|\"{1,2}([^"\\\\]|\\\\(.|\n)))*\"\"\"' => escaped.call('"""', any),
        '\"\"\"(\\\\.|[^\\\\])*?\"\"\"' => escaped.call('"""', "[^\\x{A}]"), '\"\"\"(.|\n)*?\"\"\"\"{0,2}' => nil,
        '\/\*([^*]|\*[^\/])*\*\/' => nil, '<!--([^-]|-[^-])*-->' => nil, '\/\*([^*x]|\*+[^*\/x])*\*+\/' => nil, '<[ab\n]*>' => nil
      }.each do |rule, expected|
        status, output, errors = export("textmate", "#{rule}  emit :WORD")
        patterns = JSON.parse(output).dig("repository", "initial", "patterns") if status.zero?
        expect([rule, patterns&.first]).to eq([rule, expected])
        expect(errors).to match(/one line at a time|lazy quantifier/) unless expected
      end
    end

    it "keeps a lazy string within one line as one pattern" do
      patterns = exported("textmate", "\\\".*?\\\"  emit :STRING\n'((?!x').)*x'  emit :NAME").dig("repository", "initial", "patterns")
      expect(patterns.map { |pattern| pattern.fetch("match") }).to eq(['"(?:(?!")[^\\x{A}])*"', "'(?:(?!x')[^\\x{A}])*x'"])
    end

    it "shows a difference between two rules as the rules are written, not after a lookahead was added" do
      expect(diagnostic("textmate", "x.*?end  emit :STRING\n[a-z]+  emit :IDENT").fetch("message")).to include('"xenda"')
    end

    it "reports a lexer class path that cannot name a scope" do
      path = write_file("paint.flexr", "%%\n!  emit :OPERATOR\n%%\nclass Ünicode < Flexr::Lexer\nend\n")
      err = StringIO.new
      status = Flexr::CLI.run(["export", path, "--to", "textmate", "--format", "json"], out: StringIO.new, err: err)

      expect(status).not_to eq(0)
      expect(JSON.parse(err.string).first.fetch("message")).to include("class")
    end

    it "writes a lexer state as a region that ends with the rules that leave the state" do
      grammar = exported("textmate", <<~'SPEC')
        %x quoted
        %%
        \"  push :quoted; emit :STRING
        <quoted>[^"\\\n]+  emit :WORD
        <quoted>\"  pop; emit :STRING
        <quoted>\n  pop; skip
      SPEC

      string = { "0" => { "name" => "string.quoted" } }
      expect(grammar.fetch("repository")).to eq(
        "initial" => { "patterns" => [{ "begin" => '"', "beginCaptures" => string, "end" => '(")|(\\x{A})',
                                        "endCaptures" => { "1" => string.fetch("0") }, "applyEndPatternLast" => 1,
                                        "patterns" => [{ "include" => "#quoted" }] }] },
        "quoted" => { "patterns" => [{ "match" => '[^\\x{A}"\\\\]+' }] }
      )
    end

    it "tries the rules that leave a state last when they must lose ties" do
      region = exported("textmate", "%x s\n%%\na  begin_state :s\n<s>b  emit :WORD\n<s>[a-c]  begin_state :initial")
        .dig("repository", "initial", "patterns", 0)
      expect(region).to eq("begin" => "a", "end" => "[a-c]", "applyEndPatternLast" => 1, "patterns" => [{ "include" => "#s" }])
      expect(exported("textmate", "%x s\n%%\na  push :s\n<s>x  skip\n<s>[xy]  pop\n<s>z  skip").dig("repository", "initial", "patterns", 0))
        .to include("end" => "[xy]", "applyEndPatternLast" => 1)
      never = exported("textmate", "%x s\n%%\na  push :s\n<s>b  skip").dig("repository", "initial", "patterns", 0)
      expect(never).to include("end" => "(?!)")

      found = diagnostic("textmate", "%x s\n%%\na  push :s\n<s>b  pop\n<s>[bc]  emit :WORD\n<s>[a-c]  pop")
      expect(found.fetch("message")).to include("leave a state together")
    end

    it "rejects state changes that do not return to the state before them" do
      {
        "%x a b\n%%\nx  begin_state :a\n<a>y  begin_state :b" => "from state :a to :b",
        "%x a\n%%\nx  push :a\n<a>y  begin_state :initial" => "from state :a to :initial",
        "%x a\n%%\nx  begin_state :a\n<a>y  push :initial" => "from state :initial to :a",
        "%x a\n%%\nx  push :a; push :a\n<a>y  pop" => "only one state operation"
      }.each { |body, message| expect(diagnostic("textmate", body).fetch("message")).to include(message) }
    end

    it "preserves an existing output when verification fails" do
      path = write_file("paint.tmLanguage.json", "existing\n")
      status, output, errors = export("textmate", numbers.sub("\\.[0-9]+", "(\\.[0-9]{4,})?"), "-o", path)

      expect(status).not_to eq(0)
      expect(output).to be_empty
      expect(errors).to include('"0.0000"')
      expect(File.binread(path)).to eq("existing\n")
    end
  end

  describe "Monarch" do
    before { skip "Monarch export checks ECMAScript regexps with Node.js" unless node? }

    it "maps push, pop, and state switches to Monarch actions" do
      body = <<~'SPEC'
        %x quoted loud angle
        %%
        [a-z]+  emit :IDENT
        [ ]+  skip
        \"  push :quoted; emit :DELIMITER
        "<"  push :angle; emit :DELIMITER
        <quoted>[a-z]+  emit :CONTENTS
        <quoted>!  begin_state :loud; emit :OPERATOR
        <quoted>\"  pop; emit :DELIMITER
        <loud>\"  pop; emit :DELIMITER
        <angle>">"  pop; emit :DELIMITER
      SPEC
      mapping = write_file("tokens.json", JSON.generate(tokens: { CONTENTS: "string" }))
      language = exported("monarch", body, "--token-map", mapping)

      expect(language).to include("unicode" => true, "includeLF" => true, "start" => "root")
      tokenizer = language.fetch("tokenizer")
      expect(tokenizer.keys).to eq(%w[root flexr_quoted flexr_loud flexr_angle])
      expect(tokenizer.fetch("root")).to eq([
        ["[a-z]+", "identifier"], [" +", ""],
        ['"', { "token" => "delimiter", "next" => "@flexr_quoted" }],
        ["<", { "token" => "delimiter", "next" => "@flexr_angle" }]
      ])
      expect(tokenizer.fetch("flexr_quoted")).to eq([
        ["[a-z]+", "string"],
        ["!", { "token" => "operator", "switchTo" => "@flexr_loud" }],
        ['"', { "token" => "delimiter", "next" => "@pop" }]
      ])
    end

    it "escapes characters that Monarch would expand inside a regexp" do
      language = exported("monarch", '"$S1@x"  emit :OPERATOR')

      source = language.dig("tokenizer", "root", 0, 0)
      expect(source).not_to include("$")
      expect(source).not_to include("@")
      expect(Regexp.new(source.gsub("\\x", "\\u00")).match("$S1@x").to_s).to eq("$S1@x")
    end

    it "moves a multiline string into a state that pops at its closing delimiter" do
      body = <<~'SPEC'
        \"(?:\\.|[^"\\])*\"  emit :STRING
        [a-z]+  emit :IDENT
        [ \n]  skip
      SPEC
      tokenizer = exported("monarch", body).fetch("tokenizer")

      expect(tokenizer.keys).to eq(%w[root flexr_multiline_0])
      expect(tokenizer.dig("root", 0)).to eq(['"', { "token" => "string", "next" => "@flexr_multiline_0" }])
      expect(tokenizer.fetch("flexr_multiline_0"))
        .to eq([['"', { "token" => "string", "next" => "@pop" }], ["\\\\[^\\x0A]", "string"], ["[^\"\\\\]+", "string"]])
    end

    it "gives each block its own state beside a lexer state of the same name" do
      body = <<~'SPEC'
        %x multiline_0
        %%
        \/\*(?~\*\/)\*\/  emit :COMMENT
        \{-(?~-\})-\}  emit :COMMENT
        [ \n]  skip
        <multiline_0>[a-z]+  emit :IDENT
      SPEC
      tokenizer = exported("monarch", body).fetch("tokenizer")

      expect(tokenizer.keys).to eq(%w[root flexr_multiline_0 flexr_multiline_0_ flexr_multiline_1])
      expect(tokenizer.fetch("root").first(2).map { |_, action| action.fetch("next") }).to eq(%w[@flexr_multiline_0_ @flexr_multiline_1])
      expect(tokenizer.fetch("flexr_multiline_0")).to eq([["[a-z]+", "identifier"]])
      expect(tokenizer.fetch("flexr_multiline_1").map(&:first)).to eq(["-\\}", "[^\\-]+", "[\\x00-\\u{D7FF}\\u{E000}-\\u{10FFFF}]"])
    end

    it "rejects state changes on whitespace runs that an editor would split at line boundaries" do
      body = <<~'SPEC'
        %x space
        %%
        [ \n]+  push :space; emit :WHITESPACE
        <space>"x"  emit :IDENT
      SPEC
      found = diagnostic("monarch", body)

      expect(found.fetch("message")).to include("cannot repeat a state operation")
      expect(located_source(found)).to include("push :space")
    end

    it "returns to the root state where Flexr pops an empty stack" do
      states = ->(body) { exported("monarch", body).fetch("tokenizer").transform_values { |rules| rules.map { |_, action| action.is_a?(Hash) ? action.except("token") : {} } } }
      expect(states.call("[a-z]+  emit :IDENT\n\\)  pop; emit :DELIMITER")).to eq("root" => [{}, { "switchTo" => "@root" }])
      expect(states.call("%x a b empty_b\n%%\nx  begin_state :a\ny  push :b\n<a>y  begin_state :b\n<b>z  pop\n<b>x  push :initial")).to eq(
        "root" => [{ "switchTo" => "@empty_a" }, { "next" => "@flexr_b" }], "empty_a" => [{ "switchTo" => "@empty_b" }],
        "empty_b" => [{ "switchTo" => "@root" }, { "next" => "@flexr_initial" }],
        "flexr_initial" => [{ "switchTo" => "@flexr_a" }, { "next" => "@flexr_b" }], "flexr_a" => [{ "switchTo" => "@flexr_b" }],
        "flexr_b" => [{ "next" => "@pop" }, { "next" => "@flexr_initial" }], "flexr_empty_b" => []
      )
    end

    it "rejects an action with more than one state operation" do
      body = <<~SPEC
        %x a b
        %%
        "("  push :a; push :b; emit :DELIMITER
        <a>")"  pop
        <b>"]"  pop
      SPEC
      found = diagnostic("monarch", body)

      expect(found.fetch("message")).to match(/one state operation/)
    end

    it "rejects a repetition whose body can match the empty string" do
      found = diagnostic("monarch", "x(?:ab|a?)*y  emit :IDENT")

      expect(found.fetch("message")).to match(/repetition.*empty string/)
      expect(located_source(found)).to include("(?:ab|a?)*")
      expect(diagnostic("monarch", "(?:a(?=(?:b?)*c)|d)+  emit :IDENT").fetch("message")).to eq(found.fetch("message"))
    end

    it "reports where ECMAScript and Onigmo would match different lengths" do
      check = Flexr::Export::EcmascriptCheck.new
      witness = check.first_difference([Flexr::Export::EcmascriptCheck::Pair.new(onigmo: "a|ab", ecmascript: "ab|a")], %w[x ab])

      expect(witness).to have_attributes(pair_index: 0, input: "ab", offset: 0, onigmo: 1, ecmascript: 2)
    end

    it "fails when Node.js is unavailable" do
      original = ENV.fetch("FLEXR_NODE", nil)
      ENV["FLEXR_NODE"] = File.join(@directory, "missing-node")
      status, output, errors = export("monarch", '"!"  emit :OPERATOR')

      expect(status).not_to eq(0)
      expect(output).to be_empty
      expect(errors).to include("Node.js")
    ensure
      original ? ENV["FLEXR_NODE"] = original : ENV.delete("FLEXR_NODE")
    end
  end
end
