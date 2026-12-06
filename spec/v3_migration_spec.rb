# frozen_string_literal: true

require "stringio"

RSpec.describe "v3 migration checks" do
  def check(path, *arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(["check", path, *arguments], out: output, err: errors)
    [status, output.string, errors.string]
  end

  { "LF" => "\n", "CRLF" => "\r\n" }.each do |label, newline|
    it "reports v3 artifact and option requirements with #{label} source locations without executing the spec" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "migration.flexr.rb")
        source = "# UTF-8: é\nraise 'must not execute'\nclass MigrationLexer < Flexr::Lexer\n  backend :firstmatch\n" \
                 "  option :unicode, :experimental\n  rule(/a/, skip: true)\nend\n"
        source = source.gsub("\n", newline)
        File.binwrite(path, source)

        status, output, errors = check(path, "--target", "3.0", "--format", "json")

        expect(status).to eq(0), errors
        items = JSON.parse(output)
        expect(items.map { |item| item.fetch("code") }).to contain_exactly("FLEXR-I006", "FLEXR-W026")
        notice = items.find { |item| item.fetch("code") == "FLEXR-I006" }
        expect(notice.fetch("message")).to include("schema 3", "ABI 3", "regenerate")
        expect(notice.fetch("help")).to include("migration-v3.md")
        warning = items.find { |item| item.fetch("code") == "FLEXR-W026" }
        offset = source.b.index(":experimental")
        expect(warning.fetch("location")).to eq([offset, offset + ":experimental".bytesize])
        expect(warning.fetch("message")).to include("removed in flexr 3.0")
      end
    end
  end

  it "reports only the regeneration notice for a specification that already meets v3 requirements" do
    path = File.expand_path("../examples/json/lexer.flexr.rb", __dir__)
    status, output, errors = check(path, "--target", "3.0", "--format", "json", "--warn", "none")

    expect(status).to eq(0), errors
    expect(JSON.parse(output).map { |item| item.fetch("code") }).to eq(["FLEXR-I006"])
  end

  it "fails warn-as-error when the specification uses a removed option" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "migration.flexr.rb")
      File.write(path, "class MigrationLexer < Flexr::Lexer\n  option :experimental\n  rule(/a/, skip: true)\nend\n")

      status, = check(path, "--target", "3.0", "--warn-as-error")

      expect(status).to eq(1)
    end
  end

  it "keeps the v2 target separate from the v3 target" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "migration.flexr.rb")
      File.write(path, "class MigrationLexer < Flexr::Lexer\n  option :experimental\n  rule(/a/, skip: true)\nend\n")

      _, output, = check(path, "--target", "2.0", "--format", "json")

      expect(JSON.parse(output).map { |item| item.fetch("code") }).to eq(["FLEXR-I002"])
    end
  end

  it "rejects unknown targets and evaluation" do
    [["check", "fixture.rb", "--target", "4.0"], ["check", "fixture.rb", "--target", "3.0", "--eval"],
     ["stats", "fixture.rb", "--target", "3.0"]].each do |arguments|
      expect(Flexr::CLI.run(arguments, out: StringIO.new, err: StringIO.new)).to eq(2)
    end
  end

  it "warns about option :experimental only when deprecation warnings are enabled" do
    original = Warning[:deprecated]
    define = -> { Class.new(Flexr::Lexer) { option :experimental } }

    Warning[:deprecated] = false
    expect { define.call }.not_to output.to_stderr

    Warning[:deprecated] = true
    expect { define.call }.to output(/option :experimental is deprecated.*removed in flexr 3\.0/).to_stderr
  ensure
    Warning[:deprecated] = original
  end
end
