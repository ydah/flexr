# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"

RSpec.describe "characters that start no rule" do
  def messages(encoding: Encoding::UTF_8, &rules)
    klass = Class.new(Flexr::Lexer) do
      encoding encoding
      class_eval(&rules)
    end
    spec = klass.__flexr_spec
    spec.options = spec.options.merge(warn_level: :all)
    Flexr::Automaton::Compiler.new(spec).compile.diagnostics.select { |item| item.code == "FLEXR-I008" }.map(&:message)
  end

  it "names the characters that a state leaves out" do
    gaps = messages do
      rule(/(?:.|\n)/, emit: :ANY)
      state(:string) { rule(/[^"\\]+|"/, emit: :PART) }
      state(:word) { rule(/[\t\n\r -`{-~]+/, emit: :UPPER) }
    end

    expect(gaps).to eq([
      'no rule in state :string starts with "\\\\"',
      'no rule in state :word starts with "a".."z", control characters, all non-ASCII characters'
    ])
  end

  it "finds single non-ASCII characters and counts every left context" do
    expect(messages { rule(/[^é🍣]/, emit: :ANY) })
      .to eq(['no rule in state :initial starts with some non-ASCII characters, such as "é"'])
    expect(messages { rule(/[^🍣]/, emit: :ANY) })
      .to eq(['no rule in state :initial starts with some non-ASCII characters, such as "🍣"'])
    expect(messages { rule(/^#|[^#]/, emit: :ANY) }).to be_empty
  end

  it "reports bytes of binary lexers" do
    expect(messages(encoding: Encoding::BINARY) { rule(/[\x00-\x7f]/n, emit: :ASCII) })
      .to eq(['no rule in state :initial starts with "\x80".."\xFF"'])
  end

  it "appears only with --warn all and does not fail the check" do
    Dir.mktmpdir("flexr-gaps-") do |directory|
      path = File.join(directory, "words.flexr")
      File.write(path, "%%\n[a-z]+  emit :WORD\n%%\nclass Words < Flexr::Lexer\nend\n")
      checks = [[], %w[--warn all --warn-as-error]].map do |options|
        out = StringIO.new
        [Flexr::CLI.run(["check", path, "--format", "json", *options], out: out, err: StringIO.new),
         JSON.parse(out.string).map { |item| item.fetch("code") }]
      end

      expect(checks).to eq([[Flexr::CLI::EXIT_OK, []], [Flexr::CLI::EXIT_OK, ["FLEXR-I008"]]])
    end
  end
end
