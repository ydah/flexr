# frozen_string_literal: true

require "flexr/source/semantic_diff"
require "stringio"

RSpec.describe "flexr diff" do
  def compare(left, right, *options)
    Dir.mktmpdir("flexr-diff-") do |directory|
      old_path = File.join(directory, "left.flexr")
      new_path = File.join(directory, "right.flexr")
      [old_path, new_path].zip([left, right]).each do |path, body|
        body = "%%\n#{body}" unless body.start_with?("%")
        File.write(path, "#{body}\n%%\nraise 'the specification must not execute'\nclass DiffLexer < Flexr::Lexer\nend\n")
      end
      out = StringIO.new
      err = StringIO.new
      status = Flexr::CLI.run(["diff", old_path, new_path, *options], out: out, err: err)
      [status, out.string, err.string]
    end
  end

  def compare_json(left, right)
    status, output, errors = compare(left, right, "--format", "json")
    expect(errors).to be_empty
    [status, JSON.parse(output, symbolize_names: true).fetch(:states)]
  end

  # The runtime DSL also supports several patterns within a single firstmatch rule.
  def compare_lexers(left, right)
    inputs = [left, right].map do |lexer|
      Flexr::Source::SemanticDiff::Input.from_lexer(lexer)
    end
    change = Flexr::Source::SemanticDiff.new(*inputs, limit: 100_000).states.fetch(0)
    Flexr::CLI.diff_state_json(change)
  end

  it "notes changed end-of-input actions without changing the result" do
    rules = "%x one\n%x two\n%%\na  emit :A\n"
    left = "#{rules}<<EOF>>  emit :END\n<one><<EOF>>  emit :OLD\n<two>b  emit :B"
    right = "#{rules}<<EOF>>  emit :END\n<one><<EOF>>  emit :NEW\n<two>b  emit :B\n<two><<EOF>>  emit :TWO"
    note = "  note: <<EOF>> action %s, which is outside this comparison\n"

    expect(compare(left, right)).to eq([0, <<~TEXT, ""])
      state initial:
        no change
      state one:
        no change
      #{format(note, 'changed').chomp}
      state two:
        no change
      #{format(note, 'added').chomp}
    TEXT
    expect(compare(right, left).fetch(1)).to end_with(format(note, "removed"))
    expect(compare(left, right, "--format", "markdown").fetch(1)).to include("    #{format(note, 'changed')}")
    status, states = compare_json(left, right)
    expect([status, states.map { |state| state.values_at(:state, :status, :eof_action) }])
      .to eq([0, [["initial", "equal", nil], %w[one equal changed], %w[two equal added]]])
    expect(states.first).not_to have_key(:eof_action)
  end

  it "compares a working file against its Git revision without evaluating either source" do
    Dir.mktmpdir("flexr-diff-git-") do |repo|
      path = File.join(repo, "space in name.flexr")
      left = "# Git fixture\n%%\na  emit :A\n%%\nraise 'never evaluate'\nclass GitLexer < Flexr::Lexer\nend\n"
      File.write(path, left)
      expect(system("git", "-C", repo, "init", "-q")).to be(true)
      expect(system("git", "-C", repo, "add", "--", File.basename(path))).to be(true)
      expect(system("git", "-C", repo, "-c", "user.name=Test", "-c", "user.email=test@example.com",
                    "-c", "commit.gpgsign=false", "commit", "-qm", "lexer")).to be(true)
      File.write(path, left.sub(":A", ":B"))
      out = StringIO.new
      err = StringIO.new
      expect(Flexr::CLI.run(["diff", "--base", "HEAD", path, "--format", "markdown"], out: out, err: err)).to eq(1)
      expect(err.string).to be_empty
      expect(out.string).to include("initial", '"a" at byte 0', ":A", ":B", "line 3")
      expect(Flexr::CLI.run(["diff", "--base", "missing-ref", path], out: out, err: err)).to eq(2)
      expect(err.string).to include("missing-ref")

      File.write(File.join(repo, "new.flexr"), left)
      summary = File.join(repo, "summary")
      outputs = File.join(repo, "outputs")
      env = {"FLEXR_BASE" => "HEAD", "FLEXR_SPECS" => "**/*.flexr", "GITHUB_STEP_SUMMARY" => summary,
             "GITHUB_OUTPUT" => outputs}
      action = File.expand_path("../actions/lexer-diff/compare.rb", __dir__)
      expect(system(env, RbConfig.ruby, action, chdir: repo)).to be(true)
      expect(File.read(summary)).to include("Specification added.", '"a" at byte 0', ":B")
      expect(File.read(outputs)).to eq("changed=true\n")
    end
  end

  it "reports the shortest source and both selected body lengths for each changed state" do
    left = <<~SPEC
      %x string
      %%
      [0-9]+  emit :NUMBER
      "."  emit :DOT
      <string>[a-z]+  emit :TEXT
    SPEC
    right = left.sub('"."  emit :DOT') { |rule| "[0-9]+\\.  emit :FLOAT\n#{rule}" }
    status, states = compare_json(left, right)
    expect(status).to eq(1)
    initial, string = states
    expect(initial).to include(state: "initial", status: "different", input: "0.", offset: 0)
    expect(initial[:left]).to include(length: 1, effect: hash_including(token: "NUMBER"))
    expect(initial[:right]).to include(length: 2, effect: hash_including(token: "FLOAT"))
    expect(string).to eq(state: "string", status: "equal")
  end

  it "shows the preceding source prefix and offset for lookbehind differences" do
    left = '(?<=x)a  emit :A'
    right = '(?<=y)a  emit :A'
    status, states = compare_json(left, right)
    expect(status).to eq(1)
    expect(states.first).to include(input: "xa", offset: 1)
    expect(states.first[:left]).to include(length: 1)
    expect(states.first[:right]).to be_nil
  end

  it "compares shortest and longest states using the same trailing eligibility" do
    longest = <<~SPEC
      %x raw
      %%
      <raw>"a"/"b"  emit :PREFIX
      <raw>"ab"  [priority: 1] emit :WORD
    SPEC
    shortest = longest.sub("%%", "%shortest raw\n%%")
    status, states = compare_json(longest, shortest)

    expect(status).to eq(1)
    expect(states.first).to eq(state: "initial", status: "equal")
    expect(states.last).to include(state: "raw", status: "different", input: "ab", offset: 0)
    expect(states.last[:left]).to include(length: 2, effect: hash_including(token: "WORD"))
    expect(states.last[:right]).to include(length: 1, effect: hash_including(token: "PREFIX"))
  end

  it "recognizes a keyword table as equivalent to a literal rule with the same effect" do
    left = <<~SPEC
      "if"  emit :IF
      [a-z]+  emit :WORD
    SPEC
    right = <<~SPEC
      %keywords WORD "if"
      %%
      [a-z]+  emit :WORD
    SPEC
    expect(compare_json(left, right)).to eq([0, [{ state: "initial", status: "equal" }]])

    status, states = compare_json(left, right.sub('"if"', '"if" => :COND'))
    expect(status).to eq(1)
    expect(states.first).to include(input: "if", offset: 0)
    expect(states.first[:right][:effect]).to include(token: "COND")
  end

  it "reports changed static state operations while preserving skip versus no match" do
    preamble = "%x one two\n%%\n"
    left = "#{preamble}x  push :one; skip"
    right = "#{preamble}x  push_state :two; skip"
    status, states = compare_json(left, right)
    expect(status).to eq(1)
    expect(states.first).to include(input: "x", offset: 0)
    expect(states.first[:left][:effect]).to include(action: "skip", state_operations: [%w[push one]])
    expect(states.first[:right][:effect]).to include(action: "skip", state_operations: [%w[push two]])

    status, states = compare_json(left, preamble)
    expect(status).to eq(1)
    expect(states.first[:left][:length]).to eq(1)
    expect(states.first[:right]).to be_nil
  end

  it "returns an inconclusive result for reachable Ruby actions with unknown effects" do
    dynamic = 'x  emit token_from_input'
    status, states = compare_json(dynamic, dynamic)
    expect(status).to eq(2)
    expect(states.first).to include(state: "initial", status: "inconclusive", reason: a_kind_of(String))
  end

  it "leaves invalid literal state targets in actions opaque during static reading" do
    source = 'a  begin_state("\xff")'
    status, states = compare_json(source, source)
    expect(status).to eq(2)
    expect(states.first).to include(status: "inconclusive", reason: /opaque/)
  end

  it "renders non-UTF-8 binary witnesses as JSON byte arrays" do
    left = <<~'SPEC'
      %encoding ASCII-8BIT
      %%
      \xff  emit :BYTE
    SPEC
    status, states = compare_json(left, left.sub(":BYTE", ":OTHER"))
    expect(status).to eq(1)
    expect(states.first).to include(input: [255], offset: 0)
  end

  it "preserves binary token names in JSON" do
    expect(Flexr::CLI.diff_json_name("\xff".b.to_sym)).to eq([255])
  end

  it "finds a changed ordered endpoint even when the accepted language is equal" do
    left = <<~SPEC
      %backend firstmatch
      %%
      a|ab  emit :A
    SPEC
    status, states = compare_json(left, left.sub("a|ab", "ab|a"))
    expect(status).to eq(1)
    expect(states.first).to include(status: "different", input: "ab", offset: 0)
    expect([states.first[:left][:length], states.first[:right][:length]]).to eq([1, 2])
  end

  it "proves the longest pattern of a firstmatch rule agrees with a greedy alternative" do
    left = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule([/a/, /ab/], emit: :A)
    end
    right = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/ab|a/, emit: :A)
    end
    expect(compare_lexers(left, right)).to eq(state: "initial", status: :equal)
  end

  it "distinguishes the first matching rule from the longest matching rule" do
    rules = <<~SPEC
      a  emit :SHORT
      ab  emit :LONG
    SPEC
    status, states = compare_json("%backend firstmatch\n%%\n#{rules}", rules)
    expect(status).to eq(1)
    expect(states.first).to include(status: "different", input: "ab", offset: 0)
    expect(states.first[:left]).to include(length: 1, effect: hash_including(token: "SHORT"))
    expect(states.first[:right]).to include(length: 2, effect: hash_including(token: "LONG"))
  end

  it "stops following firstmatch rules that an earlier rule has already beaten" do
    left = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a/, emit: :A)
      rule(/a{200}b/, emit: :LONG)
    end
    right = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a/, emit: :A)
    end
    inputs = [left, right].map { |lexer| Flexr::Source::SemanticDiff::Input.from_lexer(lexer) }

    results = Flexr::Source::SemanticDiff.new(*inputs, limit: 50).states

    expect(results.map { |state| state.result.status }).to eq([:equal])
  end

  it "preserves declaration order across local and inherited firstmatch rules" do
    state = "<inside>ab  emit :LONG"
    initial = "a  emit :SHORT"
    preamble = "%backend firstmatch\n%s inside\n%%\n"
    left = "#{preamble}#{state}\n#{initial}"
    right = "#{preamble}#{initial}\n#{state}"

    status, states = compare_json(left, right)
    expect(status).to eq(1)
    expect(states.first).to eq(state: "initial", status: "equal")
    expect(states.last).to include(state: "inside", status: "different", input: "ab", offset: 0)
    expect([states.last[:left][:length], states.last[:right][:length]]).to eq([2, 1])
  end

  it "reports ordered differences on binary input as byte arrays" do
    left = <<~'SPEC'
      %encoding ASCII-8BIT
      %backend firstmatch
      %%
      \xff|\xffa  emit :BYTE
    SPEC
    right = left.sub('\xff|\xffa', '\xffa|\xff')
    status, states = compare_json(left, right)
    expect(status).to eq(1)
    expect(states.first).to include(input: [255, 97], offset: 0)
    expect([states.first[:left][:length], states.first[:right][:length]]).to eq([1, 2])
  end

  it "compares firstmatch accepts with their right and left context" do
    left = <<~SPEC
      %backend firstmatch
      %%
      (?<=x)a(?!bc)  emit :A
    SPEC
    status, states = compare_json(left, left.sub("<=x", "<=y"))
    expect(status).to eq(1)
    expect(states.first).to include(input: "xa", offset: 1)
    expect(states.first[:left]).to include(length: 1)
    expect(states.first[:right]).to be_nil

    status, states = compare_json(left, left.sub("(?!bc)", ""))
    expect(status).to eq(1)
    expect(states.first).to include(input: "xabc", offset: 1)
    expect(states.first[:left]).to be_nil
    expect(states.first[:right]).to include(length: 1)
  end

  it "keeps CRLF together when comparing an ordered grapheme match" do
    left = <<~'SPEC'
      %backend firstmatch
      %%
      \X  emit :CHAR
    SPEC
    status, states = compare_json(left, left.sub('\X', '(?m:.)'))
    expect(status).to eq(1)
    expect(states.first).to include(input: "\r\n", offset: 0)
    expect([states.first[:left][:length], states.first[:right][:length]]).to eq([2, 1])
  end

  it "tests trailing context after choosing the longest pattern of a firstmatch rule" do
    left, right = [[/a/, /ab/], /a/].map do |patterns|
      Class.new(Flexr::Lexer) do
        backend :firstmatch
        rule(patterns, followed_by: /b/, emit: :FIRST)
        rule(/ab/, emit: :SECOND)
      end
    end
    change = compare_lexers(left, right)
    expect(change).to include(status: :different, input: "ab", offset: 0)
    expect(change[:left]).to include(length: 2, effect: hash_including(token: "SECOND"))
    expect(change[:right]).to include(length: 1, effect: hash_including(token: "FIRST"))
  end

  it "checks the terminal anchor of the selected vendored pattern before trying the next rule" do
    left = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule([/a/, /a[[:digit:]]$/], emit: :A)
    end
    right = Class.new(Flexr::Lexer) do
      backend :firstmatch
      rule(/a[[:digit:]]$/, emit: :A)
      rule(/a/, emit: :A)
    end
    change = compare_lexers(left, right)
    expect(change).to include(status: :different, input: "a0 ", offset: 0, left: nil)
    expect(change[:right]).to include(length: 1, effect: hash_including(token: "A"))
  end

  it "keeps firstmatch uncertainty local to the states with native case folding" do
    source = <<~SPEC
      %backend firstmatch
      %x native
      %%
      a+  emit :A
      <native>(?i:ss)  emit :NATIVE
    SPEC
    status, states = compare_json(source, source)
    expect(status).to eq(2)
    expect(states.first).to eq(state: "initial", status: "equal")
    expect(states.last).to include(state: "native", status: "inconclusive", reason: a_kind_of(String))
  end

  it "leaves bounded nullable Ruby repetitions inconclusive" do
    left = <<~SPEC
      %backend firstmatch
      %%
      (?:a?|b){1,3}a  emit :A
    SPEC
    right = left.sub("(?:a?|b){1,3}", "(?:a?|b)(?:a?|b)?(?:a?|b)?")
    status, states = compare_json(left, right)
    expect(status).to eq(2)
    expect(states.first).to include(status: "inconclusive", reason: /firstmatch/)
  end

  it "leaves a contextual replay with an incompatible input encoding inconclusive" do
    left = Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      backend :firstmatch
      rule(/\u00e9(?=a)/, emit: :A)
    end
    right = Class.new(Flexr::Lexer) { encoding Encoding::BINARY }
    expect(compare_lexers(left, right)).to include(status: :inconclusive, reason: /UTF-8.*ASCII-8BIT/)
  end

  it "reports static parse errors at the right-hand source" do
    status, output, errors = compare('"x"  emit :X', "x")
    expect(status).to eq(2)
    expect(output).to be_empty
    expect(errors).to include("right.flexr", "FLEXR-E010")
  end

  it "attributes a trailing-context compile error to the input where it occurs" do
    left = '"x"/a*  emit :X'
    status, output, errors = compare(left, '"x"  emit :X')
    expect(status).to eq(2)
    expect(output).to be_empty
    expect(errors).to include("left.flexr", "FLEXR-E005")
  end

  it "rejects evaluation" do
    status, output, errors = compare('"x"  emit :X', '"x"  emit :Y', "--eval")
    expect(status).to eq(2)
    expect(output).to be_empty
    expect(errors).to include("requires a statically readable spec")
  end
end
