# frozen_string_literal: true

require "stringio"

RSpec.describe "v3 migration checks" do
  def check(path, *arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(["check", path, *arguments], out: output, err: errors)
    [status, output.string, errors.string]
  end

  it "reports the regeneration notice without executing the specification" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "migration.flexr.rb")
      File.write(path, "raise 'must not execute'\nclass MigrationLexer < Flexr::Lexer\n  rule(/a/, skip: true)\nend\n")

      status, output, errors = check(path, "--target", "3.0", "--format", "json", "--warn", "none")

      expect(status).to eq(0), errors
      items = JSON.parse(output)
      expect(items.map { |item| item.fetch("code") }).to eq(["FLEXR-I006"])
      expect(items.first.fetch("message")).to include("schema 3", "ABI 3", "regenerate gem-backed lexers")
      expect(items.first.fetch("help")).to include("standalone lexers embed their runtime", "migration-v3.md")
    end
  end

  it "rejects option :experimental with migration guidance in checks and runtime declarations" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "migration.flexr.rb")
      File.write(path, "class MigrationLexer < Flexr::Lexer\n  option :unicode, :experimental\n  rule(/a/, skip: true)\nend\n")

      status, _, errors = check(path, "--target", "3.0")

      expect(status).to eq(2)
      expect(errors).to include("option :experimental was removed in flexr 3.0", "migration-v3.md")
    end
    expect { Class.new(Flexr::Lexer) { option :experimental } }
      .to raise_error(ArgumentError, /option :experimental was removed in flexr 3\.0/)
  end

  it "keeps the v2 target separate from the v3 target" do
    path = File.expand_path("../examples/json/lexer.flexr.rb", __dir__)

    _, output, = check(path, "--target", "2.0", "--format", "json", "--warn", "none")

    expect(JSON.parse(output).map { |item| item.fetch("code") }).to eq(["FLEXR-I002"])
  end

  it "rejects unknown targets and evaluation" do
    [["check", "fixture.rb", "--target", "4.0"], ["check", "fixture.rb", "--target", "3.0", "--eval"],
     ["stats", "fixture.rb", "--target", "3.0"]].each do |arguments|
      expect(Flexr::CLI.run(arguments, out: StringIO.new, err: StringIO.new)).to eq(2)
    end
  end
end
