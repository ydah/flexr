# frozen_string_literal: true

require "stringio"

RSpec.describe "what flexr export rejects" do
  def export(source, to: "rouge", map: nil)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      File.binwrite(path, "#{source}\n%%\nclass RejectedLexer < Flexr::Lexer\nend\n")
      args = ["export", path, "--to", to]
      if map
        File.write(File.join(directory, "map.json"), JSON.generate(map))
        args.push("--token-map", File.join(directory, "map.json"))
      end
      output = StringIO.new
      errors = StringIO.new
      status = Flexr::CLI.run(args, out: output, err: errors)
      [status, output.string, errors.string]
    end
  end

  def blockers(source, **) = export(source, **)[2].scan(/^error\[FLEXR-E036\]: (.*)$/).flatten

  it "names each option and action that an editor grammar cannot represent" do
    {
      "%encoding BINARY\n%%\na  emit :A" => "requires UTF-8 input",
      "%option reject\n%%\na  emit :A" => "cannot represent candidate rejection",
      "%%\na  { reject! }\n[a-z]  emit :A" => "cannot represent candidate rejection",
      "%option allow_empty_match\n%%\na*  emit :A" => "cannot represent allow_empty_match",
      "%option input_stack\n%%\na  emit :A" => "cannot represent input_stack",
      "%%\na  { scan_until(\"b\"); emit :A }" => "cannot represent an opaque rule action",
      "%%\na  emit :A\n<<EOF>>  emit :E" => "cannot represent EOF actions",
      "%%\na  push :gone" => "cannot enter unknown state :gone",
      "%%\na  { foo }" => "cannot represent an opaque rule action",
      "%%\na/b  emit :A" => "cannot represent trailing context",
      "%%\na  [after_token: [:B]] emit :A\nb  emit :B" => "cannot represent previous-token filters (after_token: or not_after_token:)"
    }.each do |source, reason|
      expect([source, blockers(source)]).to match([source, include("Rouge export #{reason}")])
    end
  end

  it "accepts the other options and a map of tokens and channels" do
    status, output, errors = export("%%\na+  emit :A\nb  [channel: :notes] emit :B\nc  emit :C", map: { tokens: { A: "Keyword" }, channels: { notes: "Comment" } })
    expect([status, errors]).to eq([0, ""])
    expect(output.scan(/^    rule ::Regexp\.new\("(.*?)".*?Token\["(.*?)"\]/)).to eq([%w[a+ Keyword], %w[b Comment], %w[c Text]])
  end

  it "rejects a token map with another shape" do
    shape = "Rouge token map must be an object with tokens and channels mappings"
    tokens = "Rouge token map tokens must be an object mapping names to Rouge token names"
    { [] => shape, { "token" => {} } => shape, { "tokens" => [] } => tokens, { "tokens" => { "A" => 1 } } => tokens,
      { "tokens" => { "A" => "keyword" } } => tokens, { "channels" => { "a" => nil } } => tokens.sub("map tokens", "map channels") }.each do |map, message|
      expect([map, *export("%%\na  emit :A", map: map)]).to match([map, 2, "", start_with("error: #{message}\n")])
    end
  end

  it "tries rules in the order of their priority" do
    order = ->(output) { output.scan(/Token\["(.*?)"\]/).flatten }
    rules = "a  emit :A\n[ab]  [priority: 1] emit :B"
    map = { tokens: { A: "Keyword", B: "Name" } }
    expect(order.call(export("%%\n#{rules}", map: map)[1])).to eq(%w[Name Keyword])
  end
end
