# frozen_string_literal: true

require "bundler/gem_tasks"
require "digest"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "rspec/core/rake_task"
require "tmpdir"
require "flexr"
require_relative "tools/regexp_tokenizer_reference"
require_relative "tools/verification_failure"
require_relative "tools/golden"
require_relative "tools/random_rules"

RSpec::Core::RakeTask.new(:spec)
task test: :spec

module FlexrVerification
  ROOT = File.expand_path(__dir__)
  EXAMPLES = Dir[File.join(ROOT, "examples/**/*.flexr.rb")].freeze
  TOKENIZER_SPEC = File.join(ROOT, "lib/flexr/regexp/tokenizer.flexr.rb").freeze
  TOKENIZER_GENERATED = File.join(ROOT, "lib/flexr/regexp/tokenizer.rb").freeze
  VERIFICATION_SPECS = (EXAMPLES + [TOKENIZER_SPEC]).freeze
  FUZZ_OPTIONS = { error_mode: :panic }.freeze
  EXPECTED_INPUTS = {
    %r{/examples/calculator/} => "if ifx == = 12 + 3",
    %r{/examples/json/} => '{"answer": 42}',
    %r{/examples/toy_lang/} => "answer + 12",
    %r{/examples/toml/} => 'title = "flexr"',
    %r{/examples/graphql/} => 'query { user(id: 12) { name } }',
    %r{/examples/sql/} => 'select name from users where id >= 12;',
    %r{/examples/ruby_subset/} => 'class Foo "ok" end',
    %r{/examples/with_racc/} => "12 + 3",
    %r{/examples/with_lrama/} => "12 - 3",
    %r{/lib/flexr/regexp/tokenizer\.flexr\.rb\z} => "a|[a-z]+\\p{L}?"
  }.freeze
  TOKENIZER_REFERENCE_INPUTS = [
    "a|[a-z]+\\p{L}?",
    "あa",
    "aあ",
    "é|あ",
    "\\xffa".b
  ].freeze
  RUNTIME_CLASS_NAMES = {
    %r{/examples/calculator/} => "CalculatorExample::Lexer",
    %r{/examples/json/} => "JsonExample::Lexer",
    %r{/examples/toy_lang/} => "ToyLang::Lexer",
    %r{/examples/toml/} => "TomlExample::Lexer",
    %r{/examples/graphql/} => "GraphqlExample::Lexer",
    %r{/examples/sql/} => "SqlExample::Lexer",
    %r{/examples/ruby_subset/} => "RubySubset::Lexer",
    %r{/examples/with_racc/} => "WithRacc::RaccLexer",
    %r{/examples/with_lrama/} => "WithLrama::LramaLexer",
    %r{/lib/flexr/regexp/tokenizer\.flexr\.rb\z} => "Flexr::Regexp::SourceLexer"
  }.freeze
  module_function

  def input_for(spec)
    normalized = normalized_path(spec)
    EXPECTED_INPUTS.find { |pattern, _| normalized.match?(pattern) }&.last || raise("no verification input for #{spec}")
  end

  def golden_path(spec)
    name = "#{File.basename(File.dirname(spec))}_#{File.basename(spec, '.flexr.rb')}.rb"
    File.join(ROOT, "benchmark/golden", name)
  end

  def generated_source(spec)
    Flexr::Generator.new(relative_spec(spec)).generate
  end

  def relative_spec(spec)
    normalized_spec = normalized_path(spec)
    normalized_root = normalized_path(ROOT)
    relative = normalized_spec.delete_prefix("#{normalized_root}/")
    relative == normalized_spec ? normalized_spec.sub(%r{\A.*?(?=(?:examples|lib/flexr)/)}, "") : relative
  end

  def normalized_path(path)
    path.to_s.tr("\\", "/")
  end

  def normalized_source(source)
    source.gsub(/\r\n?/, "\n")
  end

  def random_unicode_string(random, max_codepoints: 8)
    codepoints = Array.new(random.rand(max_codepoints + 1)) do
      loop do
        codepoint = random.rand(0x11_0000)
        break codepoint unless codepoint.between?(0xd800, 0xdfff)
      end
    end
    codepoints.pack("U*")
  end

  def merge_ranges(ranges)
    ranges.sort_by(&:first).each_with_object([]) do |range, merged|
      if merged.empty? || range.first > merged.last.last + 1
        merged << range.dup
      else
        merged.last[1] = [merged.last.last, range.last].max
      end
    end
  end

  def lexer_outcome(lexer_class, input, **)
    { kind: :tokens, tokens: lexer_class.new(input.dup, **).tokens }
  rescue StandardError => e
    {
      kind: :error,
      class: e.class.name,
      message: e.message,
      code: if e.respond_to?(:code)
        e.code
      elsif e.respond_to?(:diagnostic)
        e.diagnostic&.code
      end,
      filename: e.respond_to?(:filename) ? e.filename : nil,
      byte_pos: e.respond_to?(:byte_pos) ? e.byte_pos : nil,
      line: e.respond_to?(:line) ? e.line : nil,
      rule: e.respond_to?(:rule) ? e.rule : nil,
      text: e.respond_to?(:text) ? e.text : nil
    }
  end

  # Full-string acceptance cannot show where a lazy repeat stops, so compare the end of the match.
  def match_end_outcomes(pattern, input, compiled, host_patterns)
    key = [pattern.source, pattern.options]
    host_expected = begin
      (host_patterns[key] ||= Regexp.new("\\A(?:#{pattern.source})", pattern.options)).match(input)&.[](0)&.bytesize
    rescue RegexpError, ArgumentError, EncodingError
      nil
    end
    recognizer = compiled[key] ||= Class.new(Flexr::Lexer) { rule(pattern, skip: true) }.recognizer
    [host_expected, recognizer.match(input, 0)&.last]
  end

  def differential_outcomes(pattern, input, compiled, host_patterns, match_end: false)
    return match_end_outcomes(pattern, input, compiled, host_patterns) if match_end

    key = [pattern.source, pattern.options]
    host_expected = begin
      (host_patterns[key] ||= Regexp.new("\\A(?:#{pattern.source})\\z", pattern.options)).match?(input)
    rescue RegexpError, ArgumentError, EncodingError
      false
    end
    if Flexr.reference_pattern?(pattern)
      reference = Flexr::Unicode::ReferenceRegexp.compiled(
        pattern, encoding: pattern.encoding, options: pattern.options, unicode: false
      )
      match = reference.match(input, 0)
      vendored_expected = !match.nil? && match.begin(0).zero? && match[0].bytesize == input.bytesize
      return unless vendored_expected == host_expected
    end

    [host_expected, (compiled[key] ||= Flexr.compile_pattern(pattern)).accept?(input)]
  end

  def random_rules_mismatch(rules, backend, input, expected, actual)
    "random rules mismatch: #{backend} input=#{input.inspect} expected=#{expected.inspect} actual=#{actual.inspect}\n" \
      "#{RandomRules.lexer_body(rules)}"
  end

  def differential_mismatch(pattern, input, expected, actual)
    "differential mismatch: #{pattern.inspect} #{input.inspect} expected=#{expected.inspect} actual=#{actual.inspect}"
  end

  def with_fuzz_lexers(spec)
    runtime_lexer = load_runtime(spec)
    class_name = runtime_lexer.name
    remove_constant(class_name)
    Dir.mktmpdir("flexr-fuzz-") do |directory|
      generated_path = File.join(directory, File.basename(spec))
      File.binwrite(generated_path, generated_source(spec))
      load generated_path
      generated_lexer = constantize(class_name)
      raise "no generated lexer found for #{spec}" unless generated_lexer&.__flexr_generated?

      yield runtime_lexer, generated_lexer
    end
  ensure
    if class_name
      remove_constant(class_name)
      parent, _, name = class_name.rpartition("::")
      constantize(parent).const_set(name, runtime_lexer)
    end
  end

  def fuzz_mismatch(spec, input, expected, actual)
    "fuzz mode mismatch: #{relative_spec(spec)} input=#{input.inspect} " \
      "runtime=#{expected.inspect} generated=#{actual.inspect}"
  end

  def replay_failure(record)
    input = FailureCase.decode_bytes(FailureCase.section(record, "input"))
    task = record.fetch("task")
    case task
    when "test:differential"
      source = FailureCase.section(record, "pattern")
      options = source.fetch("options")
      raise ArgumentError, "invalid regexp options" unless options.is_a?(Integer)

      pattern = Regexp.new(FailureCase.decode_bytes(FailureCase.section(source, "source")), options)
      raise ArgumentError, "regexp encoding differs from the recorded encoding" unless pattern.encoding.name == source.fetch("encoding")

      outcomes = differential_outcomes(pattern, input, {}, {}, match_end: record["oracle"] == "match_end")
      abort "differential replay skipped: host and vendored Unicode results differ" unless outcomes
      expected, actual = outcomes
      abort differential_mismatch(pattern, input, expected, actual) unless expected == actual
    when "fuzz"
      recorded_spec = FailureCase.section(record, "spec")
      path = recorded_spec.fetch("path")
      spec = VERIFICATION_SPECS.find { |candidate| relative_spec(candidate) == path }
      raise ArgumentError, "unknown fuzz lexer specification: #{path.inspect}" unless spec
      options = FUZZ_OPTIONS.transform_keys(&:to_s).transform_values(&:to_s)
      raise ArgumentError, "unsupported fuzz options" unless record.fetch("options") == options

      warn "Fuzz lexer specification has changed: #{path}" unless Digest::SHA256.file(spec).hexdigest == recorded_spec.fetch("sha256")
      with_fuzz_lexers(spec) do |runtime_lexer, generated_lexer|
        expected = lexer_outcome(runtime_lexer, input, **FUZZ_OPTIONS)
        actual = lexer_outcome(generated_lexer, input, **FUZZ_OPTIONS)
        abort fuzz_mismatch(spec, input, expected, actual) unless expected == actual
      end
    when "test:random_rules"
      rules = record.fetch("rules")
      raise ArgumentError, "invalid rules in verification failure" unless rules.is_a?(Array) && rules.all?(Hash)

      lexers = RandomRules.lexers(rules, "FlexrRandomRulesLexer")
      abort "random rules replay skipped: flexr rejects the rules" unless lexers
      expected = RandomRules.expected(rules, input)
      lexers.each do |backend, lexer|
        actual = RandomRules.outcome(lexer, input)
        abort random_rules_mismatch(rules, backend, input, expected, actual) unless actual == expected
      end
    else
      raise ArgumentError, "unknown verification task: #{task.inspect}"
    end
    puts "verification: #{task} case #{record.fetch('case')} passed"
  end

  def load_runtime(spec)
    class_name = runtime_class_name(spec)
    existing = constantize(class_name)
    return existing if runtime_lexer?(existing)
    remove_constant(class_name) if existing

    before = ObjectSpace.each_object(Class).to_a
    load spec
    loaded = (ObjectSpace.each_object(Class).to_a - before).find { |klass| runtime_lexer?(klass) }
    return loaded if loaded

    resolved = constantize(class_name)
    return resolved if runtime_lexer?(resolved)

    raise "no lexer class loaded from #{spec}"
  end

  def runtime_class_name(spec)
    normalized = normalized_path(spec)
    RUNTIME_CLASS_NAMES.find { |pattern, _class_name| normalized.match?(pattern) }&.last
  end

  def constantize(class_name)
    return unless class_name

    class_name.split("::").reject(&:empty?).reduce(Object) { |parent, name| parent.const_get(name) }
  rescue NameError
    nil
  end

  def remove_constant(class_name)
    return unless class_name

    parts = class_name.split("::").reject(&:empty?)
    parent = constantize(parts[0...-1].join("::"))
    parent.send(:remove_const, parts.last) if parent&.const_defined?(parts.last, false)
  end

  def runtime_lexer?(klass)
    klass.is_a?(Class) && klass != Flexr::Lexer && klass.respond_to?(:__flexr_spec) &&
      (!klass.respond_to?(:__flexr_generated?) || !klass.__flexr_generated?)
  end

  def verify_acceleration(spec)
    lexer = load_runtime(spec)
    random = Random.new(17)
    inputs = [input_for(spec)] + Array.new(32) do
      Array.new(random.rand(48..96)) { random.rand(32..126) }.pack("C*")
    end
    accelerated = inputs.map { |input| lexer.new(input, error_mode: :panic).tokens }
    remove_constant(runtime_class_name(spec))
    reference_lexer = load_runtime(spec)
    reference_lexer.accel(:none)
    reference = inputs.map { |input| reference_lexer.new(input, error_mode: :panic).tokens }
    raise "acceleration token mismatch in #{spec}" unless accelerated == reference

    remove_constant(runtime_class_name(spec))
    whole_token_lexer = load_runtime(spec)
    whole_token_lexer.accel(:strscan)
    whole_tokens = inputs.map { |input| whole_token_lexer.new(input.dup.freeze, error_mode: :panic).tokens }
    raise "whole-token acceleration mismatch in #{spec}" unless whole_tokens == reference

    lexer.compile!.machines.each_value do |machine|
      Flexr::Automaton::Accel.extract(machine.dfa).each do |region|
        256.times do |byte|
          expected = region.bytes.include?(byte)
          actual = region.regexp.match?(byte.chr(Encoding::BINARY))
          next if expected == actual

          raise "acceleration mismatch in #{spec}: state=#{region.state}, byte=#{byte}"
        end
      end
    end
  end

  def verify_dogfood(spec)
    generated_path = File.join(Dir.tmpdir, "flexr-dogfood-#{Process.pid}-#{File.basename(spec)}")
    source = generated_source(spec)
    File.binwrite(generated_path, source)
    _, stderr, status = Open3.capture3(RbConfig.ruby, "-c", generated_path)
    raise "dogfood syntax check failed for #{spec}: #{stderr}" unless status.success?
    raise "generated lexer missing compiled payload: #{spec}" unless source.include?("install_compiled!")
    raise "generated lexer contains an unfinished TODO: #{spec}" if source.include?("FLEXR-TODO")

    script = <<~RUBY
      require "json"
      load ARGV.fetch(0)
      lexer = ObjectSpace.each_object(Class).find { |klass| klass.respond_to?(:__flexr_spec) && klass != Flexr::Lexer }
      abort "no generated lexer" unless lexer
      puts JSON.generate(lexer.new(ARGV.fetch(1)).tokens)
    RUBY
    runtime_output, runtime_error, runtime_status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script,
                                                                      spec, input_for(spec))
    generated_output, generated_error, generated_status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script,
                                                                         generated_path, input_for(spec))
    raise "dogfood token mismatch for #{spec}: #{runtime_error}#{generated_error}" unless
      runtime_status.success? && generated_status.success? && runtime_output == generated_output

    return unless spec == TOKENIZER_SPEC

    reference_script = <<~RUBY
      require "json"
      require "regexp_tokenizer_reference"
      puts JSON.generate(FlexrVerification::RegexpTokenizerReference.tokens(ARGV.fetch(0)))
    RUBY
    reference_output, reference_error, reference_status = Open3.capture3(
      RbConfig.ruby, "-Itools", "-e", reference_script, input_for(spec)
    )
    raise "tokenizer reference failed: #{reference_error}" unless reference_status.success?
    raise "tokenizer reference mismatch for #{spec}" unless runtime_output == reference_output
    verify_tokenizer_reference
  ensure
    FileUtils.rm_f(generated_path) if generated_path
  end

  def verify_tokenizer_reference
    runtime_lexer = load_runtime(TOKENIZER_SPEC)
    generated_path = File.join(Dir.tmpdir, "flexr-tokenizer-reference-#{Process.pid}.rb")
    remove_constant("Flexr::Regexp::SourceLexer")
    File.binwrite(generated_path, generated_source(TOKENIZER_SPEC))
    load generated_path
    generated_lexer = Flexr::Regexp.const_get(:SourceLexer, false)

    TOKENIZER_REFERENCE_INPUTS.each do |input|
      expected = RegexpTokenizerReference.tokens(input)
      runtime = runtime_lexer.new(input).tokens
      generated = generated_lexer.new(input).tokens
      next if runtime == expected && generated == expected

      raise "tokenizer reference mismatch for #{input.inspect}: " \
            "runtime=#{runtime.inspect}, generated=#{generated.inspect}, reference=#{expected.inspect}"
    end
  ensure
    FileUtils.rm_f(generated_path) if generated_path
    remove_constant("Flexr::Regexp::SourceLexer")
    Flexr::Regexp.const_set(:SourceLexer, runtime_lexer) if runtime_lexer
  end

end

namespace :modes do
  task :equivalence do
    FlexrVerification::VERIFICATION_SPECS.each do |spec|
      generated_path = File.join(Dir.tmpdir, "flexr-mode-#{Process.pid}-#{File.basename(spec)}")
      File.binwrite(generated_path, FlexrVerification.generated_source(spec))
      script = <<~RUBY
        load ARGV.fetch(0)
        lexer = ObjectSpace.each_object(Class).find { |klass| klass.respond_to?(:__flexr_spec) && klass != Flexr::Lexer }
        abort "no lexer found" unless lexer
        p lexer.new(ARGV.fetch(1)).tokens
      RUBY
      runtime_output, runtime_error, runtime_status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script,
                                                                       spec, FlexrVerification.input_for(spec))
      generated_output, generated_error, generated_status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script,
                                                                            generated_path, FlexrVerification.input_for(spec))
      abort "mode mismatch: #{spec}\n#{runtime_error}#{generated_error}" unless runtime_status.success? && generated_status.success? && runtime_output == generated_output
    ensure
      FileUtils.rm_f(generated_path) if generated_path
    end
  end
end

task "golden:verify" do
  FlexrVerification::VERIFICATION_SPECS.each do |spec|
    golden = FlexrVerification.golden_path(spec)
    abort "missing golden snapshot: #{golden}" unless File.file?(golden)

    expected = FlexrVerification.normalized_source(File.read(golden, encoding: Encoding::UTF_8))
    actual = FlexrVerification::Golden.normalize(FlexrVerification.generated_source(spec))
    next if expected == actual

    actual_path = File.join(FlexrVerification::ROOT, "tmp/golden", File.basename(golden))
    FileUtils.mkdir_p(File.dirname(actual_path))
    File.binwrite(actual_path, actual)
    begin
      diff, = Open3.capture3("git", "--no-pager", "diff", "--no-index", "--color=never", "--", golden, actual_path)
      warn diff unless diff.empty?
    rescue Errno::ENOENT => e
      warn "git diff unavailable: #{e.message}"
    end
    abort "golden mismatch: #{spec}\ncompare with: git diff --no-index -- #{golden.dump} #{actual_path.dump}"
  end
end

desc "Run flexr generate for each verification spec under different time zones and locales and compare the bytes"
task "artifacts:reproducible" do
  environments = [{ "TZ" => "UTC", "LC_ALL" => "C" }, { "TZ" => "Asia/Tokyo", "LC_ALL" => "en_US.UTF-8" }]
  variants = { "default" => [], "literal" => %w[--table-format literal], "standalone" => %w[--standalone] }
  Dir.mktmpdir("flexr-reproducible-") do |directory|
    FlexrVerification::VERIFICATION_SPECS.each do |spec|
      relative = FlexrVerification.relative_spec(spec)
      variants.each do |variant, arguments|
        outputs = environments.each_with_index.map do |environment, index|
          output = File.join(directory, "#{index}-#{variant}-#{File.basename(relative)}")
          _stdout, stderr, status = Open3.capture3(environment, RbConfig.ruby, "-Ilib", "exe/flexr", "generate", relative,
                                                   "-o", output, *arguments, chdir: FlexrVerification::ROOT)
          abort "flexr generate failed for #{relative} (#{variant}): #{stderr}" unless status.success?
          File.binread(output)
        end
        abort "generated bytes depend on the environment: #{relative} (#{variant})" unless outputs.uniq.length == 1

        puts "#{Digest::SHA256.hexdigest(outputs.first)}  #{relative} (#{variant})"
      end
    end
  end
end

task "golden:update" do
  FlexrVerification::VERIFICATION_SPECS.each do |spec|
    golden = FlexrVerification.golden_path(spec)
    FileUtils.mkdir_p(File.dirname(golden))
    File.binwrite(golden, FlexrVerification::Golden.normalize(FlexrVerification.generated_source(spec)))
  end
end

task "accel:equivalence" do
  FlexrVerification::VERIFICATION_SPECS.each { |spec| FlexrVerification.verify_acceleration(spec) }
end

task "dogfood:verify" do
  FlexrVerification::VERIFICATION_SPECS.each { |spec| FlexrVerification.verify_dogfood(spec) }
end

task "generated:verify" do
  abort "missing committed tokenizer generated file: #{FlexrVerification::TOKENIZER_GENERATED}" unless
    File.file?(FlexrVerification::TOKENIZER_GENERATED)

  expected = FlexrVerification.normalized_source(File.binread(FlexrVerification::TOKENIZER_GENERATED))
  actual = FlexrVerification.normalized_source(FlexrVerification.generated_source(FlexrVerification::TOKENIZER_SPEC))
  abort "committed tokenizer generated file is stale" unless expected == actual

  puts "generated: committed tokenizer is reproducible"
end

task "dot:verify" do
  spec = File.join(FlexrVerification::ROOT, "examples/json/lexer.flexr.rb")
  dot_source, dot_error, dot_status = Open3.capture3(
    RbConfig.ruby, "-Ilib", "exe/flexr", "dot", spec, chdir: FlexrVerification::ROOT
  )
  abort "flexr dot failed: #{dot_error}" unless dot_status.success?

  svg, svg_error, svg_status = Open3.capture3("dot", "-Tsvg", stdin_data: dot_source)
  abort "dot -Tsvg failed: #{svg_error}" unless svg_status.success? && svg.include?("<svg")

  puts "dot: parsed #{spec} as SVG"
rescue Errno::ENOENT => e
  abort "dot executable is required for dot:verify: #{e.message}"
end

task "direct:verify" do
  spec = File.join(FlexrVerification::ROOT, "examples/json/lexer.flexr.rb")
  { packed: /direct: \{encoding: :base64, bits: (16|32), nxt: "/, literal: /direct: \{nxt: \[/ }.each do |format, table|
    source = Flexr::Generator.new(spec, options: { backend: :direct, table_format: format }).generate
    abort "#{format} direct payload is missing its flattened transition representation" unless
      source.match?(table) && !source.match?(/__flexr_generated_direct_transition|packed: \{|transitions: \[/)
  end

  puts "direct: single flattened representation present in packed and literal formats"
end

task "unicode:verify" do
  require_relative "tools/gen_unicode_automata"
  require_relative "lib/flexr/unicode/data/grapheme_automaton"

  abort "vendored grapheme automaton is stale (run ruby tools/gen_grapheme_automaton.rb UCD_DIRECTORY)" unless
    Flexr::Unicode::Data::GraphemeAutomaton::UNICODE_VERSION == Flexr::Unicode::VERSION

  abort "vendored UTF-8 automata are stale (run ruby tools/gen_unicode_automata.rb)" unless
    FlexrVerification.normalized_source(File.binread(Flexr::Unicode::PropertyAutomata::PATH)) == UnicodeAutomataGenerator.generate

  abort "vendored word boundary automaton is stale (run ruby tools/gen_unicode_automata.rb)" unless
    FlexrVerification.normalized_source(File.binread(Flexr::Unicode::PropertyAutomata::BOUNDARY_PATH)) ==
      UnicodeAutomataGenerator.generate_boundary_word

  splitter = Flexr::Unicode::Utf8Splitter
  properties = Flexr::Unicode::Data::PROPERTIES
  abort "Unicode property tables do not match the snapshot version" unless
    Flexr::Unicode::Data::VERSION == Flexr::Unicode::VERSION

  if RbConfig::CONFIG["UNICODE_VERSION"] == Flexr::Unicode::VERSION
    samples = ["\u{16EA0}", "\u{16EBB}", "a", "_", "!", "a\u0897", "\r\n"]
    [
      [/\p{Lu}/, /\p{Lu}/],
      [/\w/, /\p{Word}/],
      [/\b\w+\b/, /\b\p{Word}+\b/],
      [/\u{16EA0}/i, /\u{16EA0}/i],
      [/\X/, /\X/]
    ].each do |pattern, native|
      flexr = Flexr.compile_pattern(pattern, options: { unicode: true })
      anchored = Regexp.new("\\A(?:#{native.source})\\z", native.options)
      samples.each do |input|
        abort "Ruby Unicode mismatch for #{pattern.inspect} on #{input.inspect}" unless
          flexr.accept?(input) == anchored.match?(input)
      end
    end
  end
  properties.each do |name, ranges|
    previous = -1
    ranges.each do |lo, hi|
      abort "invalid #{name} Unicode range #{lo.inspect}..#{hi.inspect}" unless
        lo.is_a?(Integer) && hi.is_a?(Integer) && lo <= hi && lo > previous && hi <= 0x10_ffff

      previous = hi
    end
  end
  expected_alnum = FlexrVerification.merge_ranges(
    properties.fetch("L") + properties.fetch("N") + properties.fetch("Other_Alphabetic")
  )
  abort "vendored Alnum table is stale" unless properties.fetch("Alnum") == expected_alnum

  word_groups = %w[Alphabetic M Nd Pc].flat_map { |property| properties.fetch(property) }
  expected_word = FlexrVerification.merge_ranges(word_groups + [[0x200c, 0x200d]])
  abort "vendored Word table is stale" unless properties.fetch("Word") == expected_word

  scalar_count = 0
  (0..0x10_ffff).each do |codepoint|
    next if codepoint.between?(0xd800, 0xdfff)

    expected = [codepoint].pack("U").bytes.map { |byte| [byte, byte] }
    actual = splitter.split(codepoint, codepoint)
    abort "Unicode singleton mismatch at U+#{codepoint.to_s(16)}" unless actual == [expected]
    scalar_count += 1
  end

  random = Random.new(0xF1E2)
  100_000.times do
    loop do
      lo = random.rand(0x11_0000)
      hi = [lo + random.rand(17), 0x10_ffff].min
      next if lo <= 0xdfff && hi >= 0xd800

      sequences = splitter.split(lo, hi)
      abort "Unicode range split was empty for U+#{lo.to_s(16)}..U+#{hi.to_s(16)}" if sequences.empty?
      (lo..hi).each do |codepoint|
        bytes = [codepoint].pack("U").bytes
        included = sequences.any? do |sequence|
          sequence.length == bytes.length && sequence.zip(bytes).all? { |range, byte| byte.between?(*range) }
        end
        abort "Unicode range omitted U+#{codepoint.to_s(16)}" unless included
      end
      break
    end
  end
  puts "unicode: UCD #{Flexr::Unicode::VERSION}, #{properties.length} properties, " \
       "#{scalar_count} singleton and 100000 random range cases passed"
end

task "bench:regression" do
  baseline = ENV.fetch("FLEXR_BENCHMARK_BASELINE", File.join(FlexrVerification::ROOT, "benchmark/baselines/json.json"))
  command = [RbConfig.ruby, "-Ilib", "benchmark/run.rb", "--baseline", baseline, "--json"]
  stdout, stderr, status = Open3.capture3(*command, chdir: FlexrVerification::ROOT)
  abort "benchmark regression failed (#{status.exitstatus}): #{stderr}#{stdout}" unless status.success?

  puts stdout
end

desc "Profile runtime and generated scanning phases with TracePoint"
task "bench:profile" do
  ruby "benchmark/profile.rb", "--iterations", ENV.fetch("FLEXR_BENCHMARK_ITERATIONS", "1")
end

desc "Measure interpreter, YJIT, and ZJIT where supported by this Ruby"
task "bench:matrix" do
  ruby "benchmark/matrix.rb", "--iterations", ENV.fetch("FLEXR_BENCHMARK_ITERATIONS", "3")
end

namespace :test do
  desc "Compare Flexr pattern acceptance and lazy match ends with Ruby's regexp engine"
  task :differential do
    lazy_patterns = [%r{/\*.*?\*/}m, /".*?"/, /""".*?"""/m, /<!--.*?-->/m, /'.+?'/, /x.*?(?:ab|ba)/, /q[^"\n]*?ab/i,
                     /x.*?s/i, %r{<s>.*?</s>}mi, /x.*?(?-i:[Ssſ][Ssſ])/i]
    # Ruby's /i matches one character of these as several. Flexr must reject them instead of ending elsewhere.
    # Under /i, Ruby matches `[ß]` as `ss` as well as `ß`.
    fold_sensitive = [/x.*?ss/i, /x.*?ß/i, /x.*?st/i, %r{<style>.*?</style>}mi, /x[ß]*?y/i, /x.*?ss/in] # rubocop:disable Style/RedundantRegexpCharacterClass
    fold_sensitive.each do |pattern|
      Class.new(Flexr::Lexer) { rule(pattern, skip: true) }.compile!
      abort "differential: #{pattern.inspect} compiled although Ruby's /i folds one character to several"
    rescue Flexr::UnsupportedRegexpError => e
      abort "differential: #{pattern.inspect} reported #{e.diagnostic&.code}" unless e.diagnostic&.code == "FLEXR-E014"
    end
    patterns = [/[a-z]+/, /a(?:b|c)?/, /[0-9]{1,3}/, /[^\n]+/, /foo/,
                /[[:alpha:]]+/, /[[:alnum:]]+/, /\p{L}+/, /\p{Nd}+/, *lazy_patterns]
    # Lazy patterns compare match ends and draw half their inputs from their own characters.
    # Case-insensitive ones also draw characters whose case folds have several characters.
    delimiters = lazy_patterns.to_h do |pattern|
      folds = pattern.casefold? ? %w[ß ẞ ſ ﬆ ﬅ] : []
      [pattern, pattern.source.delete("\\").chars.flat_map { |char| [char, char.upcase] }.uniq + %W[\n é] + folds]
    end
    cases = Integer(ENV.fetch("FLEXR_DIFFERENTIAL_CASES", "1000000"), 10)
    seed = Integer(ENV.fetch("FLEXR_SEED", "17"), 10)
    random = Random.new(seed)
    unicode_inputs = ["", "a", "あ", "é", "ß", "Ω", "١", "　", "aあ", "éΩ", [0x18db8].pack("U")].freeze
    compiled = {}
    host_patterns = {}
    independent_cases = 0
    version_mismatches = 0
    cases.times do |index|
      pattern = patterns[random.rand(patterns.length)]
      input = if delimiters.key?(pattern) && random.rand(2).zero?
        Array.new(random.rand(16)) { delimiters.fetch(pattern).sample(random: random) }.join
      elsif random.rand(3).zero?
        random.rand(2).zero? ? unicode_inputs.sample(random: random) : FlexrVerification.random_unicode_string(random)
      else
        Array.new(random.rand(10)) { random.rand(32..126) }.pack("C*")
      end
      match_end = delimiters.key?(pattern)
      outcomes = FlexrVerification.differential_outcomes(pattern, input, compiled, host_patterns, match_end: match_end)
      unless outcomes
        version_mismatches += 1
        next
      end
      independent_cases += 1
      expected, actual = outcomes
      next if expected == actual

      FlexrVerification::FailureCase.abort_with_record(
        FlexrVerification.differential_mismatch(pattern, input, expected, actual),
        root: FlexrVerification::ROOT, task: "test:differential", seed: seed, case: index + 1, input: input,
        pattern: { source: FlexrVerification::FailureCase.encode_bytes(pattern.source), options: pattern.options,
                   encoding: pattern.encoding.name },
        oracle: match_end ? "match_end" : "full_match",
        backends: { expected: "ruby_regexp", actual: "table" }, expected: expected, actual: actual
      )
    end
    abort "differential did not exercise an independent host oracle" if independent_cases.zero?

    puts "differential: #{independent_cases} independent cases passed " \
         "(#{version_mismatches} host/vendored Unicode differences skipped; " \
         "#{fold_sensitive.length} fold-sensitive lazy patterns rejected)"
  end

  desc "Compare random rule sets in every backend with a brute-force reading of the matching rules"
  task :random_rules do
    cases = Integer(ENV.fetch("FLEXR_RANDOM_RULES_CASES", "150"), 10)
    seed = Integer(ENV.fetch("FLEXR_SEED", "17"), 10)
    random = Random.new(seed)
    rules_module = FlexrVerification::RandomRules
    built = 0
    cases.times do |index|
      rules = rules_module.rules(random)
      inputs = Array.new(20) { rules_module.input(random) }
      begin
        lexers = rules_module.lexers(rules, "FlexrRandomRulesLexer")
      rescue Flexr::CompileError => e
        FlexrVerification::FailureCase.abort_with_record(
          "random rules: the generator rejects rules that the runtime compiles: #{e.message}\n" \
          "#{rules_module.lexer_body(rules)}",
          root: FlexrVerification::ROOT, task: "test:random_rules", seed: seed, case: index + 1, input: "",
          rules: rules, backend: "generated", expected: "compiled", actual: e.message
        )
      end
      next unless lexers

      built += 1
      inputs.each do |input|
        expected = rules_module.expected(rules, input)
        lexers.each do |backend, lexer|
          actual = rules_module.outcome(lexer, input)
          next if actual == expected

          FlexrVerification::FailureCase.abort_with_record(
            FlexrVerification.random_rules_mismatch(rules, backend, input, expected, actual),
            root: FlexrVerification::ROOT, task: "test:random_rules", seed: seed, case: index + 1, input: input,
            rules: rules, backend: backend, expected: expected, actual: actual
          )
        end
      end
    end
    abort "random_rules: flexr compiled none of the #{cases} rule sets" if built.zero?

    puts "random_rules: #{built} of #{cases} rule sets passed in table, direct, and generated lexers from String and IO input"
  end
end

desc "Compare runtime and generated lexers on randomized inputs"
task :fuzz do
  cases = Integer(ENV.fetch("FLEXR_FUZZ_CASES", "10000"), 10)
  seed = Integer(ENV.fetch("FLEXR_SEED", "17"), 10)
  shard = ENV.fetch("FLEXR_FUZZ_SHARD", "0/1")
  shard_parts = %r{\A(\d+)/(\d+)\z}.match(shard)
  shard_index, shard_count = shard_parts.captures.map(&:to_i) if shard_parts
  abort "FLEXR_FUZZ_SHARD must be INDEX/TOTAL with 0 <= INDEX < TOTAL" unless shard_parts && shard_index < shard_count

  random = Random.new(seed)
  FlexrVerification::VERIFICATION_SPECS.each do |spec|
    FlexrVerification.with_fuzz_lexers(spec) do |runtime_lexer, generated_lexer|
      cases.times do |index|
        input = case random.rand(4)
        when 0
          Array.new(random.rand(128)) { random.rand(0..127) }.pack("C*").force_encoding(Encoding::UTF_8)
        when 1
          FlexrVerification.random_unicode_string(random, max_codepoints: 32)
        when 2
          Array.new(random.rand(128)) { random.rand(0..255) }.pack("C*").force_encoding(Encoding::UTF_8)
        else
          (FlexrVerification.random_unicode_string(random, max_codepoints: 16) +
            Array.new(random.rand(64)) { random.rand(32..126) }.pack("C*")).force_encoding(Encoding::UTF_8)
        end
        # Generate skipped inputs so every shard uses the same seeded sequence.
        next unless index % shard_count == shard_index

        expected = FlexrVerification.lexer_outcome(runtime_lexer, input, **FlexrVerification::FUZZ_OPTIONS)
        actual = FlexrVerification.lexer_outcome(generated_lexer, input, **FlexrVerification::FUZZ_OPTIONS)
        next if expected == actual

        FlexrVerification::FailureCase.abort_with_record(
          FlexrVerification.fuzz_mismatch(spec, input, expected, actual),
          root: FlexrVerification::ROOT, task: "fuzz", seed: seed, case: index + 1, input: input,
          spec: { path: FlexrVerification.relative_spec(spec), sha256: Digest::SHA256.file(spec).hexdigest },
          backends: { runtime: runtime_lexer.__flexr_config.backend, generated: generated_lexer.__flexr_config.backend },
          options: FlexrVerification::FUZZ_OPTIONS, expected: expected, actual: actual
        )
      end
    end
  end
  checked_cases = [cases - shard_index, 0].max.ceildiv(shard_count)
  shard_label = shard_count == 1 ? "" : " (shard #{shard})"
  puts "fuzz: #{checked_cases} inputs per example passed#{shard_label}"
end

namespace :js do
  desc "Compare generated Ruby and JavaScript lexers for the portable examples (requires Node.js)"
  task :conformance do
    require_relative "tools/javascript_conformance"

    passed = FlexrJavaScriptConformance.run(
      cases: Integer(ENV.fetch("FLEXR_JS_CASES", "500"), 10), seed: Integer(ENV.fetch("FLEXR_SEED", "17"), 10),
      report_path: ENV.fetch("FLEXR_JS_REPORT", nil)
    )
    abort "js:conformance: mismatches found" unless passed
  end
end

namespace :verification do
  desc "Replay one saved mismatch (FLEXR_FAILURE_CASE=path/to/case.json)"
  task :replay do
    path = ENV.fetch("FLEXR_FAILURE_CASE")
    FlexrVerification.replay_failure(FlexrVerification::FailureCase.read(path))
  rescue ArgumentError, KeyError, JSON::ParserError, SystemCallError, EncodingError, RegexpError, TypeError => e
    abort "Cannot replay verification failure: #{e.message}"
  end
end

namespace :examples do
  task :check do
    FlexrVerification::EXAMPLES.each do |spec|
      stdout, stderr, status = Open3.capture3(
        RbConfig.ruby, "-Ilib", "exe/flexr", "check", spec, "--format", "json", chdir: FlexrVerification::ROOT
      )
      abort "example diagnostics failed for #{spec}: #{stderr}#{stdout}" unless status.success?
      diagnostics = JSON.parse(stdout)
      abort "example diagnostics are not empty for #{spec}: #{diagnostics.inspect}" unless diagnostics.empty?
    rescue JSON::ParserError => e
      abort "example diagnostics were not JSON for #{spec}: #{e.message}\n#{stdout}#{stderr}"
    end
    puts "examples: all checks passed"
  end
end

task :coverage do
  sh RbConfig.ruby, "-Ilib", "tools/coverage.rb"
end

namespace :docs do
  task :verify do
    ruby "tools/docs_verify.rb"
  end
end

task default: :spec

desc "Measure regexp acceptance on the pinned migration corpora"
task "corpus:regexp" do
  require_relative "tools/regexp_corpus"
  puts JSON.pretty_generate(RegexpCorpus.run(File.join(FlexrVerification::ROOT, "tmp", "regexp-corpus")))
end
