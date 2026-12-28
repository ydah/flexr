# frozen_string_literal: true

require "json"
require "stringio"

RSpec.describe "firstmatch rule warnings" do
  def warnings(rules, backend: "firstmatch")
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.binwrite(path, "%backend #{backend}\n%x OTHER\n%%\n#{rules.join("\n")}\n%%\nclass Warned < Flexr::Lexer\nend\n")
      out = StringIO.new
      Flexr::CLI.run(["check", path, "--format", "json"], out: out, err: StringIO.new)
      generator = Flexr::Generator.new(path)
      generator.generate
      # FLEXR-W016 depends on the time that the build takes.
      reports = [JSON.parse(out.string), generator.diagnostics.map { |item| JSON.parse(JSON.generate(item.to_h)) }].map do |items|
        items.map { |item| item.values_at("code", "message", "note") }.reject { |code, *| code == "FLEXR-W016" }
      end
      checked, generated = reports
      expect(generated).to match_array(checked)
      checked.select { |code, *| %w[FLEXR-W001 FLEXR-W010].include?(code) }
    end
  end

  it "reports a longer rule that an earlier rule always hides" do
    expect(warnings(["=  emit :ASSIGN", "==  emit :EQUAL"])).to eq([
      ["FLEXR-W001", "rule /==/ is unreachable", 'example: "==" selects rule /=/ (first match wins, matched 1 byte)'],
      ["FLEXR-W010", "firstmatch rule /=/ and rule /==/ may change longest-match semantics", nil]
    ])
  end

  it "keeps a rule that wins where an earlier rule fails its context" do
    expect(warnings(["(a|ab)/c  emit :A", "ab  emit :AB"]).map(&:first)).not_to include("FLEXR-W001")
    expect(warnings(["=$  emit :LAST", "==  emit :EQUAL"]).map(&:first)).not_to include("FLEXR-W001")
    expect(warnings(["(?:a[ac]|[ac])/a  emit :A", "[bc]  emit :C"]).map(&:first)).not_to include("FLEXR-W001")
  end

  it "does not pair rules that select the same tokens under longest match" do
    expect(warnings(["==  emit :EQUAL", "=  emit :ASSIGN", "[a-z]+  emit :WORD", "\\d+  emit :INT"])).to be_empty
    expect(warnings(["=  emit :ASSIGN", "<OTHER>==  emit :EQUAL"])).to be_empty
  end

  it "does not call a longest-match rule unreachable when a line end or trailing context decides" do
    rules = ["[ab]+$  emit :LAST", "a{2}[ab]/[ab]+  emit :HEAD", ".  emit :ANY"]
    expect(warnings(rules, backend: "table")).to be_empty
  end
end
