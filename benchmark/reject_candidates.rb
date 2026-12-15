# frozen_string_literal: true

# Measures the work reject! does when ranking and retrying candidates.
#
#   ruby -Ilib benchmark/reject_candidates.rb
#
# The first table counts candidates for the flex manual's word-count example
# over the repository's Ruby sources. The second rejects every candidate of a
# run of `a` bytes, the worst case for one token. The third compares
# throughput with the same lexer without reject!.
require "flexr"
require "tmpdir"

module RejectCandidatesBenchmark
  UNLIMITED = 1 << 30

  # flex manual, "Actions": `frob special(); REJECT;` then `[^ \t\n]+ ++word_count;`.
  class WordCount < Flexr::Lexer
    rule("frob") { reject! }
    rule(/[^ \t\n]+/, emit: :WORD)
    rule(/[ \t\n]+/, skip: true)
  end

  # Every action rejects, so a run of n bytes ranks n + 2 candidates.
  class Everything < Flexr::Lexer
    rule(/a+/) { reject! }
    rule("aa") { reject! }
    rule("a") { reject! }
  end

  THROUGHPUT_SPECS = {
    plain: "%%\na+  emit :RUN",
    option: "%option reject\n%%\na+  emit :RUN",
    other_state: "%x other\n%%\na+  emit :RUN\n<other>b  reject!",
    rejecting: "%%\na+  text.bytesize > 2 ? reject! : emit(:RUN)"
  }.freeze

  module_function

  def cpu
    Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  end

  def candidates_for(lexer, input)
    counts = []
    candidates = Flexr::Runtime::Reject::Candidates
    original = candidates.instance_method(:reject_candidates)
    candidates.define_method(:reject_candidates) do |*arguments|
      original.bind_call(self, *arguments).tap { |found| counts << found.length }
    end
    lexer.new(input, error_mode: :token, max_reject_candidates: UNLIMITED).tokens
    counts
  ensure
    candidates.define_method(:reject_candidates, original) if original
  end

  def word_count
    corpus = Dir[File.expand_path("../lib/**/*.rb", __dir__)].map { |path| File.binread(path) }.join("\n")
    corpus = corpus.gsub(/(?<=[ \t\n])def(?=[ \t\n])/, "frob")
    counts = candidates_for(WordCount, corpus)
    puts "word count: #{corpus.bytesize} bytes, #{counts.length} rejections, " \
         "max #{counts.max} candidates, median #{counts.sort[counts.length / 2]}"
  end

  def worst_case
    puts "| `a` bytes | Candidates | Rejected token CPU (ms) | Allocated objects |"
    puts "| ---: | ---: | ---: | ---: |"
    [64, 256, 1024, 4096, 16_384].each do |size|
      input = "a" * size
      Everything.new(input, error_mode: :token, max_reject_candidates: UNLIMITED).next_token
      samples = Array.new(5) do
        GC.start
        allocated = GC.stat(:total_allocated_objects)
        started = cpu
        Everything.new(input, error_mode: :token, max_reject_candidates: UNLIMITED).next_token
        [cpu - started, GC.stat(:total_allocated_objects) - allocated]
      end
      time = samples.map(&:first).sort[2]
      objects = samples.map(&:last).sort[2]
      puts format("| %<size>d | %<count>d | %<ms>.2f | %<objects>d |", size: size, count: size + 2,
                                                                        ms: time * 1000, objects: objects)
    end
  end

  def throughput_lexers(generated)
    THROUGHPUT_SPECS.to_h do |name, body|
      class_name = "#{name.to_s.split('_').map(&:capitalize).join}#{generated ? 'Generated' : 'Runtime'}"
      source = <<~RULES
        #{body}
        "aa"  emit :PAIR
        " "   skip
        %%
        class RejectCandidatesBenchmark::#{class_name} < Flexr::Lexer
        end
      RULES
      Dir.mktmpdir do |directory|
        path = File.join(directory, "#{name}.flexr")
        File.binwrite(path, source)
        if generated
          output = File.join(directory, "#{name}.rb")
          Flexr::Generator.new(path, output: output).generate
          load output
        else
          Object.class_eval(Flexr::Source.ruby_source(path), path, 1)
        end
      end
      [name, const_get(class_name)]
    end
  end

  # Samples alternate between lexers; each times three scans.
  def throughput
    input = ("aa aaa a " * 4_000).freeze
    ratios = [false, true].map do |generated|
      lexers = throughput_lexers(generated)
      expected = lexers[:plain].new(input).tokens
      raise "token mismatch" unless lexers.except(:rejecting).values.all? { |lexer| lexer.new(input).tokens == expected }

      samples = Hash.new { |hash, key| hash[key] = [] }
      7.times do
        lexers.each do |name, lexer|
          started = cpu
          3.times { lexer.new(input).tokens }
          samples[name] << (cpu - started)
        end
      end
      median = samples.transform_values { |times| times.sort[times.length / 2] }
      median.transform_values { |time| median[:plain] / time }
    end
    puts "| Lexer | Runtime | Generated |"
    puts "| --- | ---: | ---: |"
    %i[option other_state rejecting].each do |name|
      puts format("| %<name>s | %<runtime>.2fx | %<generated>.2fx |", name: name, runtime: ratios[0][name],
                                                                       generated: ratios[1][name])
    end
  end
end

puts "Ruby #{RUBY_VERSION} (#{RUBY_PLATFORM})"
RejectCandidatesBenchmark.word_count
puts
RejectCandidatesBenchmark.worst_case
puts
RejectCandidatesBenchmark.throughput
