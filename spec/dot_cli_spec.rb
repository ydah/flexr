# frozen_string_literal: true

require "open3"
require "stringio"

require "spec_helper"

RSpec.describe "flexr dot" do
  let(:fixture) { File.expand_path("fixtures/generated.flexr", __dir__) }

  def run_dot(spec = fixture)
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(["dot", spec], out: output, err: errors)
    [status, output.string, errors.string]
  end

  it "distinguishes accepting and accelerated states with DOT attributes" do
    status, dot, errors = run_dot

    expect(status).to eq(0), errors
    expect(dot).to include('"initial_0" [shape=circle, label=""];')
    expect(dot).to include('"initial_1" [shape=doublecircle')
    expect(dot).to include('color="#D97706"', "style=filled", 'fillcolor="#FEF3C7"')
    expect(dot).to include('label="initial_1\\naccept=0"')
  end

  it "shows the condition under which a state accepts" do
    path = File.join(Dir.tmpdir, "flexr-dot-condition-#{Process.pid}.flexr")
    labels = lambda do |*patterns|
      rules = patterns.each_with_index.map { |pattern, index| "#{pattern}  emit :T#{index}" }
      File.binwrite(path, ["%%", *rules, "%%", "class DotConditionLexer < Flexr::Lexer", "end", ""].join("\n"))
      status, dot, errors = run_dot(path)
      expect(status).to eq(0), errors
      dot.scan(/accept=(.*?)"/).flatten.uniq
    end

    expect(labels.call("^a", "b$", '\R', "^c$")).to contain_exactly(
      "0 (line start)", "1 (next = EOF or LF)", "2", "2 (next = EOF or byte other than LF)",
      "3 (line start) (next = EOF or LF)"
    )
    expect(labels.call("a(?=b)", "c")).to contain_exactly("0 (lookahead)", "1")
  ensure
    FileUtils.rm_f(path) if path
  end

  it "keeps state names in quoted node IDs and escapes them" do
    source = <<~RUBY
      %emits A
      %x quoted_state
      %%
      <quoted_state>a  emit :A
      %%
      class DotNamedStateLexer < Flexr::Lexer
      end
    RUBY
    path = File.join(Dir.tmpdir, "flexr-dot-state-#{Process.pid}.flexr")
    File.binwrite(path, source)

    _status, dot, errors = run_dot(path)

    expect(errors).to be_empty
    expect(dot).to include(Flexr::CLI.dot_quote("quoted_state_0"))
    expect(dot).to include(Flexr::CLI.dot_quote("quoted_state_1"))
    expect(Flexr::CLI.dot_quote('quoted "state"')).to eq('"quoted \\"state\\""')
    expect(Flexr::CLI.dot_quote("slash\\path\nline\rreturn")).to eq('"slash\\\\path\\nline\\rreturn"')
  ensure
    FileUtils.rm_f(path) if path
  end

  it "produces Graphviz-compatible DOT" do
    _status, dot, errors = run_dot
    expect(errors).to be_empty

    begin
      svg, graphviz_errors, graphviz_status = Open3.capture3("dot", "-Tsvg", stdin_data: dot)
    rescue Errno::ENOENT
      skip "Graphviz dot executable is required for DOT compatibility verification"
    end

    expect(graphviz_status).to be_success, graphviz_errors
    expect(svg).to include("<svg")
  end
end
