# frozen_string_literal: true

require "stringio"

RSpec.describe "check --format github" do
  def check(source, *arguments)
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        File.binwrite("a,b.flexr", source)
        out = StringIO.new
        err = StringIO.new
        status = Flexr::CLI.run(["check", "a,b.flexr", "--format", "github", *arguments], out: out, err: err)
        [status, out.string, err.string]
      end
    end
  end

  it "writes one escaped annotation per warning" do
    source = "%%\r\n[a-z%]+  emit :WORD\r\nif  emit :IF\r\n%%\r\nclass Annotated < Flexr::Lexer\r\nend\r\n"
    status, out, err = check(source)

    expect([status, err]).to eq([0, ""])
    expect(out.lines.length).to eq(1)
    expect(out).to start_with("::warning file=a%2Cb.flexr,line=3,col=1,title=FLEXR-W001::rule /if/ is unreachable")
    expect(out).to include("/[a-z%25]+/", "%0Ahelp: ", "%0Anote: example: ")
    expect(check(source, "--warn-as-error").first).to eq(1)
  end

  it "writes nothing for a clean file and an error for a broken one" do
    valid = "%%\na  emit :A\n%%\nclass Annotated < Flexr::Lexer\nend\n"
    expect(check(valid)).to eq([0, "", ""])

    status, out, err = check(valid.sub("a  emit", "é[a  emit"))
    expect([status, out]).to eq([1, ""])
    expect(err).to match(/\A::error file=a%2Cb\.flexr,line=2,col=\d+,title=FLEXR-E\d+::.+\n\z/)
  end

  it "is valid only for check" do
    err = StringIO.new
    expect(Flexr::CLI.run(["stats", "lexer.flexr", "--format", "github"], out: StringIO.new, err: err)).to eq(2)
    expect(err.string).to start_with("error: github format is only valid for check\n")
  end
end
