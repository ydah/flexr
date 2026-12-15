# frozen_string_literal: true

require "flexr"
require "stringio"
require "tmpdir"

module FlexrVerification
  # Random rule sets checked against a brute-force reading of docs/reference/actions.md#reject:
  # at each position, rank (rule, body end, total end) by total length, priority, rule order, then body length.
  module RandomRules
    ALPHABET = %w[a b c].freeze
    ANCHORS = %w[^ $ \b \B \A \z].freeze
    INPUT_CHARS = ["a", "b", "c", "a", "b", " ", "\n", "é", "_"].freeze
    MAX_DFA_STATES = 2_000
    BACKENDS = %i[table direct].freeze
    EMPTY_PROBES = ["", "a", "a b\nc_é"].freeze

    module_function

    # Later rules often reuse an earlier source, so priority, order, and reject! decide between equal matches.
    def rules(random)
      random.rand(1..3).times.each_with_object([]) do |_, rules|
        source = nonempty_expression(random)
        if !rules.empty? && random.rand(2).zero?
          earlier = rules.sample(random: random).fetch("source")
          source = random.rand(2).zero? ? earlier : "#{earlier}|#{source}"
        end
        rules << {
          "source" => source,
          "priority" => random.rand(3).zero? ? random.rand(1..2) : 0,
          "followed_by" => random.rand(3).zero? ? nonempty_expression(random, 2) : nil,
          "reject" => random.rand(4).zero?
        }
      end
    end

    def input(random)
      Array.new(random.rand(8)) { INPUT_CHARS.sample(random: random) }.join
    end

    # flexr rejects empty matches, and proving that costs as much as compiling, so draw again here instead.
    def nonempty_expression(random, depth = 0)
      loop do
        source = expression(random, depth)
        return source unless EMPTY_PROBES.any? { |probe| (0..probe.length).any? { |at| matches?(source, probe, at, at, {}) } }
      end
    end

    def expression(random, depth = 0)
      sequence = Array.new(random.rand(1..3)) do
        random.rand(5).zero? ? ANCHORS.sample(random: random) : quantified(random, atom(random, depth))
      end.join
      random.rand(5).zero? && depth < 2 ? "#{sequence}|#{expression(random, depth + 1)}" : sequence
    end

    def atom(random, depth)
      return ALPHABET.sample(random: random) if depth > 3

      case random.rand(10)
      when 0..3 then ALPHABET.sample(random: random)
      when 4 then "[#{ALPHABET.sample(2, random: random).join}]"
      when 5 then "[^#{ALPHABET.sample(random: random)}]"
      when 6 then "."
      when 7 then "(?i:#{expression(random, depth + 1)})"
      when 8 then "(?:#{expression(random, depth + 1)}|#{expression(random, depth + 1)})"
      else "(?:#{expression(random, depth + 1)})"
      end
    end

    def quantified(random, atom)
      case random.rand(8)
      when 0 then "#{atom}*"
      when 1 then "#{atom}+"
      when 2 then "#{atom}?"
      when 3 then "#{atom}{#{random.rand(3)},#{random.rand(2..4)}}"
      else atom
      end
    end

    def lexer_body(rules)
      kinds = rules.each_index.map { |index| ":T#{index}" }.join(", ")
      lines = rules.each_with_index.map do |rule, index|
        options = "priority: #{rule.fetch('priority')}"
        options += ", followed_by: /#{rule.fetch('followed_by')}/" if rule.fetch("followed_by")
        if rule.fetch("reject")
          "rule(/#{rule.fetch('source')}/, #{options}) { text.length.odd? ? reject! : emit(:T#{index}) }"
        else
          "rule(/#{rule.fetch('source')}/, emit: :T#{index}, #{options})"
        end
      end
      ["emits #{kinds}", *lines].join("\n")
    end

    # Returns nil when the runtime rejects the rules. The generator must accept every rule set the runtime accepts,
    # so its CompileError propagates.
    def lexers(rules, name)
      kinds = rules.each_index.map { |index| :"T#{index}" }
      runtime = BACKENDS.to_h do |mode|
        lexer = Class.new(Flexr::Lexer)
        lexer.backend(mode)
        lexer.emits(*kinds)
        rules.each_with_index do |rule, index|
          pattern = Regexp.new(rule.fetch("source"))
          context = rule.fetch("followed_by")
          options = { priority: rule.fetch("priority"), followed_by: context && Regexp.new(context) }
          kind = kinds.fetch(index)
          if rule.fetch("reject")
            lexer.rule(pattern, **options) { text.length.odd? ? reject! : emit(kind) }
          else
            lexer.rule(pattern, emit: kind, **options)
          end
        end
        lexer.__flexr_config.options[:max_dfa_states] = MAX_DFA_STATES
        [mode, lexer.tap(&:compile!)]
      end
    rescue Flexr::CompileError
      nil
    else
      runtime.merge(generated: generated(rules, name))
    end

    def generated(rules, name)
      Dir.mktmpdir("flexr-random-rules-") do |directory|
        path = File.join(directory, "random.flexr")
        rows = rules.each_with_index.map do |rule, index|
          pattern = rule.fetch("source").dup
          pattern << "/#{rule.fetch('followed_by')}" if rule.fetch("followed_by")
          action = rule.fetch("reject") ? "text.length.odd? ? reject! : emit(:T#{index})" : "emit :T#{index}"
          "#{pattern}  [priority: #{rule.fetch('priority')}] #{action}"
        end
        File.write(path, ["%%", *rows, "%%", "class #{name} < Flexr::Lexer", "end"].join("\n"))
        source = Flexr::Generator.new(path, options: { max_dfa_states: MAX_DFA_STATES }).generate
        Flexr::Source.load_lexer(source, name)
      end
    end

    # The String and an IO read one byte at a time must agree before their result is compared.
    def outcome(lexer, input)
      string = scan(lexer.new(input, error_mode: :token))
      stream = scan(lexer.new(StringIO.new(input), chunk_size: 1, error_mode: :token))
      string == stream ? string : { "string" => string, "io, chunk_size 1" => stream }
    end

    # An error token skips the continuation search, which a raised error runs for IO input.
    def scan(scanner)
      tokens = []
      while (token = scanner.next_token)
        return [tokens, scanner.byte_pos - token[1].bytesize] if token[0] == :error

        tokens << [token[0].to_s, token[1]]
      end
      [tokens, nil]
    rescue StandardError => e
      [tokens, "#{e.class}: #{e.message}"]
    end

    def expected(rules, input)
      tokens = []
      position = 0
      while position < input.length
        index, length = winner(rules, input, position)
        return [tokens, input[0, position].bytesize] unless index

        tokens << ["T#{index}", input[position, length]]
        position += length
      end
      [tokens, nil]
    end

    def winner(rules, input, position)
      cache = {}
      candidates(rules, input, position, cache)
        .sort_by { |index, body, total| [-total, -rules[index].fetch("priority"), index, -body] }
        .find { |index, body, _| !(rules[index].fetch("reject") && body.odd?) }
        &.first(2)
    end

    def candidates(rules, input, position, cache)
      rest = input.length - position
      rules.each_with_index.flat_map do |rule, index|
        (1..rest).flat_map do |body|
          next [] unless matches?(rule.fetch("source"), input, position, position + body, cache)

          context = rule.fetch("followed_by")
          next [[index, body, body]] unless context

          (0..(rest - body)).filter_map do |length|
            [index, body, body + length] if matches?(context, input, position + body, position + body + length, cache)
          end
        end
      end
    end

    # Ruby evaluates the anchors against the whole input while the lookahead pins the match end.
    def matches?(source, input, from, to, cache)
      regexp = cache[[source, to]] ||= Regexp.new("\\G(?:#{source})(?=#{Regexp.escape(input[to..])}\\z)")
      regexp.match?(input, from)
    end
  end
end
