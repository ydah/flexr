# frozen_string_literal: true

require "open3"
require "stringio"

RSpec.describe "oedipus_lex import" do
  def import_source(source, output: nil)
    Dir.mktmpdir("flexr-oedipus") do |directory|
      path = File.join(directory, "lexer.rex")
      File.write(path, source)
      args = ["import", path, "--from", "oedipus_lex"]
      args.push("-o", output) if output
      out = StringIO.new
      err = StringIO.new
      status = Flexr::CLI.run(args, out: out, err: err)
      [status, out.string, err.string]
    end
  end

  it "imports a lexer in a clean process without a Ruby parser library" do
    script = <<~'RUBY'
      require "flexr"
      result = Flexr::Importer.import(ARGV.fetch(0), from: :oedipus_lex)
      abort result.warnings.join("\n") unless result.complete?
      puts $LOADED_FEATURES.grep(%r{/(?:ripper|prism|parser/current)\.rb\z})
    RUBY
    path = File.expand_path("fixtures/oedipus_subset.rex", __dir__)
    out, err, status = Open3.capture3({ "RUBYOPT" => nil }, RbConfig.ruby, "--disable-gems", "-Ilib", "-e", script, path)
    expect(status).to be_success, err
    expect(out).to be_empty
  end

  it "distinguishes macro references from escaped hashes and quoted token values" do
    input = <<~'REX'
      class OriginalLexer
      macro
        ID /[a-z]+/i
      rule
        /\#\{ID\}/ { [:LITERAL, '\#{ID}'] }
        /#{ ID }/o { [:IDENT, "\#{ID}"] } # literal hash
        /42/ { [:"a,b", 2.5e-1] }
        /!/ { [text, false] }
      end
    REX

    status, source, errors = import_source(input)
    expect(status).to eq(0), errors
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", source))
    expect(scope::OriginalLexer.new("\#{ID}ABC42!").tokens).to eq([
      [:LITERAL, '\#{ID}'], [:IDENT, "\#{ID}"], [:'a,b', 0.25], ["!", false]
    ])
  end

  it "keeps source order, alternation priority, macros, flags, and token values" do
    input = File.read(File.expand_path("fixtures/oedipus_subset.rex", __dir__))

    status, source, errors = import_source(input)
    expect(status).to eq(0), errors
    expect(source).to include("%backend firstmatch")
    expected = [[:FIRST, "a"], ["b", "b"], [:KEYWORD, true], [:PATH, "x/y"], [:NUMBER, 123]]
    Dir.mktmpdir("flexr-oedipus-generated") do |directory|
      path = File.join(directory, "lexer.flexr")
      File.write(path, source)
      [Flexr::Source.ruby_source(path), Flexr::Generator.new(path).generate].each do |representation|
        scope = Flexr::Source.load_ruby(representation)
        expect(scope::OriginalLexer.new("ab KW x/y 123").tokens).to eq(expected)
      end
    end
  end

  it "separates regexp flags from aligned actions and macro comments" do
    input = <<~REX
      class Aligned
      macro
        WORD /abc/i \t # keyword
      rule
        /\#{WORD}/o \t  { [:WORD, text] }
        / +/
      end
    REX
    status, source, errors = import_source(input)
    expect(status).to eq(0), errors
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("aligned.flexr", source))
    expect(scope::Aligned.new("ABC abc").tokens).to eq([[:WORD, "ABC"], [:WORD, "abc"]])
  end

  it "keeps quoted patterns and literal pairs intact in a rule file" do
    input = <<~REX
      class OriginalLexer
      rule
        /a "b"/ { ["a,b", "literal]"] }
        /#x/ { [:HASH, -1] }
        /<tag>/ { [:TAG, text.to_sym] }
        /é/ { [:NONASCII, :é] }
        /42/ do [:NUMBER, text.to_i()] end
        /q/ { next }
        /r/ { nil }
      end
    REX
    status, source, errors = import_source(input)
    expect(status).to eq(0), errors
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", source))
    expect(scope::OriginalLexer.new('a "b"#x<tag>é42qr').tokens).to eq([
      ["a,b", "literal]"], [:HASH, -1], %i[TAG <tag>], %i[NONASCII é], [:NUMBER, 42]
    ])
  end

  it "imports states, transitions, and lookahead like oedipus_lex 2.6.3" do
    status, source, errors = import_source(<<~'REX')
      class StatefulLexer
      macro
        NUMBER /\d+/
      rule
        :quote /x/       { [:shadowed, text] }
        /rpn/            :RPN # sets the state
        /"/              { [:state, :quote] }
        /#.*(?=$)/
        /#{NUMBER}/      { [:number, text.to_i] }
        /[x\s]/
        :quote /[^"\s]*(?=")/ { [:text, text] }
        :RPN   /\s+/
        :RPN   /#{NUMBER}(?!\d)/ { [:number2, text.to_i] }
        :RPN   /alg/     nil # clears the state
      end
    REX
    expect(status).to eq(0), errors
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", source))
    expect(scope::StatefulLexer.new(%(1 # 2\nrpn 34 alg 5 "xab" 6)).tokens).to eq([
      [:number, 1], %i[state RPN], [:number2, 34], [:state, nil], [:number, 5],
      %i[state quote], [:text, "ab"], %i[state quote], [:number, 6]
    ])
  end

  it "keeps a name in braces literal" do
    status, source, errors = import_source("class BraceLexer\nrule\n  /{{NAME}}/ { [:BRACES, text] }\nend\n")
    expect(status).to eq(0), errors
    scope = Flexr::Source.load_ruby(Flexr::Source.ruby_source("lexer.flexr", source))
    expect(scope::BraceLexer.new("{{NAME}}").tokens).to eq([[:BRACES, "{{NAME}}"]])
  end

  it "rejects executable interpolation and extra statements in a returned pair" do
    input = <<~'REX'
      class OriginalLexer
      rule
        /a/ { [:A, "#{raise 'must not run'}"] }
        /b/ { [:B, text]; boom }
        /c/ { [:"state", :next] }
        /d/ { |x| [:D, text] }
        /e/ { [:E, text.to_i(16)] }
        /f/ { [:F, "#@name"] }
        /g/ { [:G, "#$name"] }
        /h/ { [:H, "x"] } ; boom
        /i/ { [:I, "x" + danger] }
      end
    REX
    status, source, errors = import_source(input)
    expect(status).to eq(1)
    expect(source).to be_empty
    expect(errors.scan("unsupported Ruby action").length).to eq(9)
  end

  it "rejects executable sections, guards, states, and unsafe actions with source locations" do
    input = <<~REX
      require "support"
      class OriginalLexer < Parser
      option
        lineno
      start
        advance
      rule
        active? /x/ handle_x
        : /y/
        | /y/ { [:Y, text] }
        :initial /z/ :STRING
        /a/ { [:A, Kernel.system("invalid")] }
        /b/ :MISSING
      end
    REX

    Dir.mktmpdir("flexr-existing") do |path|
      output = File.join(path, "keep.rb")
      File.write(output, "untouched")
      status, source, errors = import_source(input, output: output)

      expect(status).to eq(1)
      expect(source).to be_empty
      expect(File.read(output)).to eq("untouched")
      expect(errors).to match(/lexer\.rex:1: .*header/)
      expect(errors).to match(/lexer\.rex:2: .*superclass/)
      expect(errors).to match(/lexer\.rex:4: .*lineno/)
      expect(errors).to match(/lexer\.rex:6: .*start/)
      expect(errors).to match(/lexer\.rex:8: .*predicate/)
      expect(errors).to match(/lexer\.rex:9: .*group/)
      expect(errors).to match(/lexer\.rex:11: .*state/)
      expect(errors).to match(/lexer\.rex:12: .*action/)
      expect(errors).to match(/lexer\.rex:13: .*state/)
    end
  end

  it "rejects interpolation and regexps outside the shared first-match subset" do
    input = <<~'REX'
      class OriginalLexer
      rule
        /#{MISSING}/ { [:X, text] }
        /#{raise "do not run"}/ { [:X, text] }
        /^a/ { [:X, text] }
        /(?:ab)*/ { [:X, text] }
        /a(?<=b)/ { [:X, text] }
        /a/n { [:X, text] }
        /".*?"/ { [:X, text] }
      end
    REX

    status, source, errors = import_source(input)

    expect(status).to eq(1)
    expect(source).to be_empty
    expect(errors).to include("MISSING", "interpolation", "anchor", "empty", "lookbehind", "flag", "lazy quantifiers")
  end

  it "reports incomplete sections, macros, and unsupported regexps on their lines" do
    rules = ->(*lines) { ["class OriginalLexer", "rule", *lines, "end", ""].join("\n") }
    word = "  /a/ { [:A, text] }"
    macros = ->(*lines) { rules.call(word).sub("rule\n") { ["macro", *lines, "rule\n"].join("\n") } }
    {
      "# comment\n" => ["1: add a lexer class declaration", "1: close the specification with end"],
      "class OriginalLexer\nend\n" => ["1: add an importable rule"],
      "# encoding: EUC-JP\n#{rules.call(word)}" => ["1: convert the source to UTF-8 and update the encoding comment"],
      "# coding: utf-8\n#{rules.call(word)}" => [],
      "#\n#\n# coding: EUC-JP\n#{rules.call(word)}" => [],
      "class OriginalLexer\n# \xFF\n" => ["1: convert the source to UTF-8 before importing"],
      "#{rules.call(word)}\n# note\nputs 1\n" => ["7: move Ruby footer code"],
      macros.call("  word /a/") => ["3: define a macro as CONSTANT /regexp/"],
      macros.call("  WORD") => ["3: define a macro as CONSTANT /regexp/"],
      macros.call("  WORD /a/", "  WORD /b/") => ["4: duplicate macro WORD"],
      macros.call("  WORD /a/ b") => ["3: unexpected text after macro regexp"],
      macros.call("  WORD /a/ # note") => [],
      rules.call("  /[[:alpha:]]/ { [:A, text] }") => ["3: rewrite Unicode property or POSIX class patterns"],
      rules.call("  /a(?~b)/ { [:A, text] }") => ["3: rewrite absence groups"],
      rules.call(word, '  /a\b/ { [:A, text] }') => ["4: rewrite regexp anchors"],
      rules.call('  /(a|b*)\1/ { [:A, text] }') => ['3: \1 is not supported by flexr (for a capture limited to a or b'],
      rules.call("  /a/ { [:state, :NEXT] }") => ["3: state NEXT has no rules"]
    }.each do |source, expected|
      status, output, errors = import_source(source)
      warnings = errors.lines.grep(/\Awarning/)
      expect(warnings.length).to eq(expected.length), "#{source}\n#{errors}"
      warnings.zip(expected) { |warning, text| expect(warning).to include("lexer.rex:#{text}") }
      expect([status, output.empty?]).to eq(expected.empty? ? [0, false] : [1, true])
    end
  end
end
