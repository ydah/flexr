# frozen_string_literal: true

require "stringio"

RSpec.describe "source diagnostic locations" do
  around do |example|
    Dir.mktmpdir("flexr-source-locations") do |directory|
      @path = File.join(directory, "lexer.flexr")
      example.run
    end
  end

  def span(fragment)
    offset = @source.b.index(fragment.b)
    [offset, offset + fragment.bytesize]
  end

  it "locates rule-file diagnostics in the authored bytes, including CRLF" do
    @path = File.join(File.dirname(@path), "lexer.l")
    row = '"x"    emit :SECOND'
    @source = ["# é", "%%", '"x"    emit :FIRST', row, "%%", "class SourceLocationFixture < Flexr::Lexer", "end"].join("\r\n")
    File.binwrite(@path, @source)

    output = StringIO.new
    expect(Flexr::CLI.run(["check", @path, "--warn", "all", "--format", "json"], out: output)).to eq(0)
    diagnostics = JSON.parse(output.string)
    expect(diagnostics.find { |item| item.fetch("code") == "FLEXR-W001" }).to include("location" => span(row))
    expect(diagnostics.map { |item| item.fetch("code") }).not_to include("FLEXR-I004")

    errors = StringIO.new
    status = Flexr::CLI.run(["generate", @path, "--warn-as-error", "--color", "never"], err: errors)
    expect(status).to eq(1)
    expect(errors.string).to include("#{@path}:4:1", "4 | #{row}")
    expect { Flexr::Generator.new(@path, options: { warn_as_error: true }).generate }
      .to raise_error(Flexr::CompileError) { |e| expect(e.diagnostic.location).to eq(span(row)) }
  end

  it "reports original rule lines in a Markdown diff" do
    left = @path
    right = File.join(File.dirname(left), "new.flexr")
    File.write(left, "%%\nx  emit :OLD\n%%\nclass Mini < Flexr::Lexer\nend\n")
    File.write(right, "# note\n\n%%\nx  emit :NEW\n%%\nclass Mini < Flexr::Lexer\nend\n")

    output = StringIO.new
    expect(Flexr::CLI.run(["diff", left, right, "--format", "markdown"], out: output)).to eq(1)
    expect(output.string).to include("left rule at line 2", "right rule at line 4")
  end
end
