# frozen_string_literal: true

require "json"
require "flexr"
require "flexr/cli"
require "flexr/skeleton"
require "flexr/javascript/conformance"

module FlexrJavaScriptConformance
  ROOT = File.expand_path("..", __dir__)
  EXAMPLES = %w[json toml graphql sql calculator toy_lang].freeze
  CORPUS = File.join(ROOT, "spec/fixtures/javascript_conformance")

  module_function

  # Compares the generated Ruby and JavaScript lexers of each portable example
  # on skeleton inputs, the corpus files, and seeded mutations of the corpus.
  def run(out: $stdout, cases: 500, seed: 17, report_path: nil)
    reports = EXAMPLES.to_h do |name|
      spec = File.join(ROOT, "examples/#{name}/lexer.flexr")
      parsed = Flexr::CLI.read_spec(spec)
      skeleton = Flexr::Skeleton.new(Flexr::CLI.compile(parsed), encoding: parsed.config.fetch(:encoding)).report
      corpus = Dir[File.join(CORPUS, name, "*")].map { |path| File.binread(path).force_encoding(Encoding::UTF_8) }
      fuzz = mutations(corpus, Random.new(seed), cases)
      inputs = { skeleton: skeleton.fetch(:cases).map { |item| item.slice(:state, :input) },
                 corpus: corpus.map { |input| { state: "initial", input: input } },
                 fuzz: fuzz.map { |input| { state: "initial", input: input } } }
      result = Flexr::JavaScript::Conformance.new(spec).compare(inputs.values.flatten)
      out.puts format("%<name>-10s %<matched>5d/%<compared>-5d runs matched (skeleton %<skeleton>d, corpus %<corpus>d, " \
                      "fuzz %<fuzz>d inputs x error modes %<modes>s)",
                      name: name, matched: result.fetch(:matched), compared: result.fetch(:compared),
                      skeleton: inputs[:skeleton].length, corpus: inputs[:corpus].length, fuzz: inputs[:fuzz].length,
                      modes: result.fetch(:error_modes).join(","))
      result.fetch(:mismatches).first(5).each do |item|
        out.puts "  #{item.fetch(:error_mode)} #{item.fetch(:input).inspect[0, 120]}: #{item.fetch(:reason)}"
      end
      [name, result.merge(inputs: inputs.transform_values(&:length))]
    end
    File.write(report_path, JSON.pretty_generate(reports)) if report_path
    reports.values.all? { |result| result.fetch(:mismatches).empty? }
  end

  # Deterministic mutations: splice, delete, duplicate, and insert ASCII,
  # multibyte UTF-8, or arbitrary bytes into corpus documents.
  def mutations(corpus, random, count)
    pool = ["\"", "'", "\\", "\n", "\r", "\t", " ", "-", "+", ".", "e", "#", "--", "{", "}", "[", "]", "(", ")",
            ",", ":", "=", "!", "$", "@", "|", "&", ";", "<", ">", "*", "/", "true", "null", "SELECT", "...",
            "é", "日本", "😀", " "]
    Array.new(count) do
      text = corpus.sample(random: random).b
      text = text.byteslice(random.rand(text.bytesize), random.rand(1..256)) || "".b
      random.rand(1..6).times do
        position = text.empty? ? 0 : random.rand(text.bytesize + 1)
        case random.rand(5)
        when 0 then text = text.byteslice(0, position) + pool.sample(random: random).b + text.byteslice(position..).to_s
        when 1 then text = text.byteslice(0, position) + random.rand(256).chr + text.byteslice(position..).to_s
        when 2 then text = text.byteslice(0, position) + text.byteslice([position + random.rand(1..8), text.bytesize].min..).to_s
        when 3 then text += text.byteslice(position, random.rand(1..16)).to_s
        else text = text.byteslice(0, position) + corpus.sample(random: random).b.byteslice(0, random.rand(1..32)) +
                    text.byteslice(position..).to_s
        end
      end
      text
    end
  end
end
