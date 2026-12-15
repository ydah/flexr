# frozen_string_literal: true

require "json"

def prepare(directory, target)
  require "fileutils"
  require_relative "../benchmark/run"

  %w[json toml graphql sql ruby_subset].each do |workload|
    specification = File.expand_path("../examples/#{workload}/lexer.flexr", __dir__)
    input = Flexr::Benchmarking::DEFAULT_INPUTS.find { |pattern, _| pattern.match?(specification) }.last
    parsed = Flexr::Source.read(specification)
    lexer = Flexr::Source.load_lexer(parsed.source, parsed.class_name)
    output = File.join(directory, workload)
    FileUtils.mkdir_p(output)
    File.binwrite(File.join(output, "input"), input)
    File.binwrite(File.join(output, "expected.json"), JSON.generate(lexer.new(input).tokens))
    Flexr::Generator.new(specification, output: File.join(output, "lexer.rb"),
                        options: { standalone: true, target_ruby: target }).generate
  end

  output = File.join(directory, "ruby_regexp")
  FileUtils.mkdir_p(output)
  specification = File.join(output, "words.flexr")
  File.write(specification, <<~FLEXR)
    %%
    (?<word>[a-z]+)/:  emit(:WORD, captures[:word])
    ":"                skip
    %%
    class OrderedWords < Flexr::Lexer
    end
  FLEXR
  File.write(File.join(output, "input"), "ruby:")
  File.write(File.join(output, "expected.json"), JSON.generate([[:WORD, "ruby"]]))
  Flexr::Generator.new(specification, output: File.join(output, "lexer.rb"),
                       options: { standalone: true, ruby_regexp: true, target_ruby: target }).generate
end

def verify(directory)
  load File.expand_path("lexer.rb", directory)
  lexer = case File.basename(directory)
          when "json" then JsonExample::Lexer
          when "toml" then TomlExample::Lexer
          when "graphql" then GraphqlExample::Lexer
          when "sql" then SqlExample::Lexer
          when "ruby_subset" then RubySubset::Lexer
          when "ruby_regexp" then OrderedWords
          else abort "unknown workload: #{directory}"
          end
  input = File.binread(File.join(directory, "input")).force_encoding(Encoding::UTF_8).freeze
  expected = JSON.parse(File.binread(File.join(directory, "expected.json")))
  actual = JSON.parse(JSON.generate(lexer.new(input).tokens))
  abort "#{lexer} token parity failed on #{RUBY_DESCRIPTION}" unless actual == expected

  puts "#{lexer} matched #{actual.length} tokens on Ruby #{RUBY_VERSION}"
end

case ARGV.fetch(0)
when "prepare" then prepare(ARGV.fetch(1), ARGV.fetch(2))
when "verify" then verify(ARGV.fetch(1))
else abort "expected prepare or verify"
end
